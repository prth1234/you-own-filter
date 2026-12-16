import { readFile, writeFile, mkdir, stat, readdir, rename } from 'node:fs/promises';
import { basename, dirname, join, resolve } from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { parse } from 'csv-parse/sync';
import { createClient } from '@supabase/supabase-js';
import sharp from 'sharp';
import categories from '../lib/categories.json' with { type: 'json' };
import { parseChat, parseTime } from './whatsapp.mjs';
import { classifyCategory } from '../lib/classify.mjs';

const exec = promisify(execFile);
const args = process.argv.slice(2);
const readArg = key => args.includes(key) ? args[args.indexOf(key) + 1] : null;
const source = resolve(readArg('--source') || 'export');
const order = readArg('--date-order') || 'DMY';
const offset = readArg('--utc-offset') || '+00:00';
const useAI = args.includes('--ai');
if (!['DMY', 'MDY', 'YMD'].includes(order) || !/^[+-](?:0[0-9]|1[0-4]):[0-5][0-9]$/.test(offset)) {
  throw new Error('Use --date-order DMY, MDY or YMD and --utc-offset ±HH:MM.');
}
const mode = readArg('--target') || process.env.STORAGE_MODE || 'local';
const dry = args.includes('--dry-run');
const bucket = 'archive-media';
const kinds = { Image: 'image', 'Link/Reel': 'link', Note: 'note', PDF: 'pdf' };
const prefixes = new Set([...Object.keys(categories), 'NT', 'IM']);
const codes = new Map(Object.entries(categories).map(([code, label]) => [label, code]));

function date(value) {
  const match = /^(\d{2})\/(\d{2})\/(\d{2}|\d{4}) (\d{1,2}):(\d{2}):(\d{2}) (AM|PM)$/.exec(value);
  if (!match) throw new Error('Unknown CSV date format');
  const [, day, month, year, hour, minute, second, suffix] = match;
  return parseTime(`${day}/${month}/${year}`, `${hour}:${minute}:${second}`, suffix, 'DMY', offset);
}

function safeFile(value) {
  if (!value || value !== basename(value) || value.includes('\\')) throw new Error('Invalid attachment filename in CSV');
  return value;
}

async function fileExists(path) {
  try { return (await stat(path)).isFile(); }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
}

async function findAttachment(name) {
  const extracted = join(source, name);
  if (await fileExists(extracted)) return { path: extracted };
  const zip = readArg('--zip') || join(dirname(source), basename(source) + '.zip');
  if (await fileExists(zip)) {
    const { stdout } = await exec('unzip', ['-Z1', zip], { maxBuffer: 4_000_000 });
    const entries = stdout.split(/\r?\n/).filter(entry => basename(entry) === name);
    if (entries.length === 1) return { zip, entry: entries[0] };
  }
  return null;
}

const csvPath = join(source, 'whatsapp_chat_table.csv');
const textFiles = (await readdir(source)).filter(name => name.toLowerCase().endsWith('.txt'));
const chatPath = readArg('--chat') ? resolve(readArg('--chat'))
  : textFiles.includes('_chat.txt') ? join(source, '_chat.txt')
    : textFiles.length === 1 ? join(source, textFiles[0]) : null;
const entries = [];
if (readArg('--chat') || !await fileExists(csvPath)) {
  if (!chatPath) throw new Error('Provide an extracted WhatsApp chat directory or specify --chat /path/to/chat.txt.');
  const raw = parseChat(await readFile(chatPath, 'utf8'), order, offset);
  for (const entry of raw) {
    const { message, attachment } = entry;
    const file = attachment ? await findAttachment(attachment) : null;
    if (!file && attachment) {
      message.kind = message.url ? 'link' : 'note';
      message.text = [message.text, `[Attachment unavailable: ${attachment}]`].filter(Boolean).join('\n');
      message.object_path = null;
    }
    entries.push({ message, attachment: file });
  }
} else {
  const rows = parse(await readFile(csvPath), { bom: true, columns: true, skip_empty_lines: true });
  const seen = new Set();
  for (const [position, row] of rows.entries()) {
    const { ID, Type, URL, Tagged_Filename, Original_Filename, Text_Tag_Notes, Source_Date } = row;
    const kind = kinds[Type];
    const category = codes.get(row.Category) || (Object.hasOwn(categories, row.Category) ? row.Category : null);
    const prefix = ID?.split('-')[0];
    if (!kind || !category || !prefixes.has(prefix) || !/^[A-Z]{2}-\d{3,}$/.test(ID) || seen.has(ID)) {
      throw new Error(`Invalid category, type or duplicate ID at CSV line ${position + 2}`);
    }
    seen.add(ID);
    const object_path = kind === 'image' ? `seed/${ID}.jpg` : kind === 'pdf' ? `seed/${ID}.pdf` : null;
    let attachment;
    if (object_path) {
      const name = safeFile(Tagged_Filename || Original_Filename);
      const tagged = join(source, 'tagged_photos', name);
      attachment = await fileExists(tagged) ? { path: tagged } : await findAttachment(name);
      if (!attachment) throw new Error(`Missing attachment for ${ID}.`);
    }
    const link = (URL ?? '').trim();
    if (kind === 'link' && !/^https?:\/\//i.test(link)) throw new Error(`Invalid link in ${ID}`);
    entries.push({
      attachment,
      message: {
        uid: 'seed-' + ID, id: ID, category, kind, text: Text_Tag_Notes ?? '',
        url: link || null, file_name: Original_Filename || Tagged_Filename || null, object_path,
        created_at: date(Source_Date), album: null, source_order: position,
      },
    });
  }
}
if (!entries.length) throw new Error('No WhatsApp messages found.');
if (!['local', 'supabase'].includes(mode)) throw new Error('Use --target local or --target supabase.');

const counts = entries.reduce((summary, { message }) => {
  summary[message.kind] = (summary[message.kind] || 0) + 1;
  return summary;
}, {});
console.log(`Validated ${entries.length} messages and attachments.`, counts);
if (dry) process.exit(0);
if (useAI) {
  if (!process.env.OPENAI_API_KEY) throw new Error('Set OPENAI_API_KEY before enabling --ai.');
  console.log('Requesting AI categories for text and link domains. Media files stay local to this import.');
  let position = 0;
  let failures = 0;
  await Promise.all(Array.from({ length: 3 }, async () => {
    while (position < entries.length) {
      const { message } = entries[position++];
      let hostname;
      try { if (message.url) hostname = new URL(message.url).hostname; } catch {}
      if (!message.text || message.text.startsWith('[Attachment unavailable:')) {
        if (!hostname) continue;
      }
      try { message.category = await classifyCategory({ text: message.text, kind: message.kind, hostname }); }
      catch { failures++; }
    }
  }));
  if (failures) console.log(`Kept the existing category for ${failures} item(s) where AI suggestions failed.`);
}

const privateDir = resolve('.local-data');
const db = mode === 'supabase' ? openDatabase() : null;
function openDatabase() {
  const { SUPABASE_URL, SUPABASE_SECRET_KEY } = process.env;
  if (!SUPABASE_URL || !SUPABASE_SECRET_KEY) throw new Error('Set SUPABASE_URL and SUPABASE_SECRET_KEY before importing.');
  return createClient(SUPABASE_URL, SUPABASE_SECRET_KEY, { auth: { persistSession: false } });
}

async function save(path, data, contentType) {
  if (!db) {
    const target = join(privateDir, 'media', path);
    await mkdir(dirname(target), { recursive: true });
    await writeFile(target, data);
    return;
  }
  for (let attempt = 0; attempt < 4; attempt++) {
    const { error } = await db.storage.from(bucket).upload(path, data, { contentType, upsert: false });
    if (!error || /already exists|duplicate/i.test(error.message)) return;
    const code = Number(error.statusCode);
    if (attempt === 3 || (code >= 400 && code < 500 && code !== 429)) throw new Error(`Upload failed for ${path}: ${error.message}`);
    await new Promise(resolveDelay => setTimeout(resolveDelay, 500 * 2 ** attempt));
  }
}

const assets = entries.filter(entry => entry.attachment);
let cursor = 0;
let completed = 0;
await Promise.all(Array.from({ length: 6 }, async () => {
  while (cursor < assets.length) {
    const { message, attachment } = assets[cursor++];
    const bytes = attachment.path ? await readFile(attachment.path)
      : (await exec('unzip', ['-p', attachment.zip, attachment.entry], { encoding: 'buffer', maxBuffer: 55_000_000 })).stdout;
    if (message.kind === 'image') {
      const image = sharp(bytes, { limitInputPixels: 55_000_000 }).rotate();
      const { format } = await image.metadata();
      const thumbnail = await image.clone().resize({ width: 680, height: 520, fit: 'inside', withoutEnlargement: true })
        .webp({ quality: 76 }).toBuffer();
      const original = format === 'jpeg' ? bytes : await image.resize({
        width: 2600, height: 2600, fit: 'inside', withoutEnlargement: true,
      }).jpeg({ quality: 88 }).toBuffer();
      await save(message.object_path, original, 'image/jpeg');
      await save('thumb/' + message.object_path.replace(/\.jpg$/, '.webp'), thumbnail, 'image/webp');
    } else {
      if (bytes.subarray(0, 5).toString() !== '%PDF-') throw new Error('The attachment does not start with a PDF header.');
      await save(message.object_path, bytes, 'application/pdf');
    }
    completed++;
    if (completed % 100 === 0 || completed === assets.length) console.log(`Stored ${completed}/${assets.length} attachments.`);
  }
}));

const messages = entries.map(entry => entry.message);
if (!db) {
  const path = join(privateDir, 'messages.json');
  const existing = await fileExists(path) ? JSON.parse(await readFile(path, 'utf8')) : { messages: [], counters: {} };
  const keys = new Set(existing.messages.map(item => item.uid));
  const ids = new Set(existing.messages.map(item => item.id));
  for (const message of messages) {
    if (!keys.has(message.uid)) {
      if (ids.has(message.id)) throw new Error(`Message ID already in use: ${message.id}. Import into a fresh archive.`);
      existing.messages.push(message);
    }
  }
  await writeFile(path + '.seed', JSON.stringify(existing));
  await rename(path + '.seed', path);
} else {
  for (let start = 0; start < messages.length; start += 200) {
    const batch = messages.slice(start, start + 200);
    const { error } = await db.from('messages').upsert(batch, { onConflict: 'uid', ignoreDuplicates: true });
    if (error) throw new Error(`Rows starting at ${start + 1}: ${error.message}`);
  }
  const { count, error } = await db.from('messages').select('uid', { head: true, count: 'exact' }).like('uid', 'seed-%');
  if (error || count === null || count < entries.length) throw new Error('Cloud import could not be verified.');
  console.log(`Verified ${count} imported rows in Supabase.`);
}
console.log(`Import finished with ${messages.length} timeline rows in ${mode} mode.`);
