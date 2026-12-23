import { createHmac, createHash, timingSafeEqual } from 'node:crypto';
import { readFile, writeFile, mkdir, rename, access } from 'node:fs/promises';
import { join, dirname } from 'node:path';
import { createClient } from '@supabase/supabase-js';
import { NextRequest } from 'next/server';
import sharp from 'sharp';
import type { Category, Message } from './model';

export const bucket = 'archive-media';
export const cookieName = 'archive_session';
export const sessionAge = 60 * 60 * 24 * 7;
function localWorkspace() {
  const configured = process.env.HOUSE_NOTES_LOCAL_DIR;
  return configured || join(process.cwd(), '.local-data');
}
function recordsPath() { return join(localWorkspace(), 'messages.json'); }
function mediaPath(name: string) { return join(localWorkspace(), 'media', name); }

export function localMode() {
  return process.env.STORAGE_MODE === 'local' && !process.env.VERCEL;
}
function required(name: string) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing ${name}`);
  return value;
}
const options = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } };
function admin() {
  return createClient(required('SUPABASE_URL'), required('SUPABASE_SECRET_KEY'), options);
}
function same(a: string, b: string) {
  const digest = (value: string) => createHash('sha256').update(value).digest();
  return timingSafeEqual(digest(a), digest(b));
}

const failuresByClient = new Map<string, number>();
let windowEnds = 0;
let failedAttempts = 0;

function signInLocally(password: string, client: string) {
  const now = Date.now();
  if (now >= windowEnds) {
    windowEnds = now + 15 * 60_000;
    failedAttempts = 0;
    failuresByClient.clear();
  }
  const failures = failuresByClient.get(client) ?? 0;
  if (failures >= 5 || failedAttempts >= 20) {
    throw new HttpError(429, 'Too many attempts. Try again in 15 minutes.');
  }
  if (same(password, required('LOCAL_PASSWORD'))) {
    failuresByClient.delete(client);
    return true;
  }
  failuresByClient.set(client, failures + 1);
  failedAttempts++;
  return false;
}
export async function signIn(password: string, client: string) {
  if (localMode()) return signInLocally(password, client);
  const email = required('OWNER_EMAIL').trim().toLowerCase();
  const auth = createClient(required('SUPABASE_URL'), required('SUPABASE_PUBLISHABLE_KEY'), options);
  const { data, error } = await auth.auth.signInWithPassword({ email, password });
  if (error?.status === 429) throw new HttpError(429, 'Too many attempts. Try again in a few minutes.');
  if (error && error.status !== 400 && error.status !== 401 && error.status !== 422) {
    throw new HttpError(503, 'Sign-in is temporarily unavailable.');
  }
  return data.user?.email?.toLowerCase() === email && !!data.session;
}
function signature(value: string) {
  const secret = required('SESSION_SECRET');
  if (secret.length < 32) throw new Error('SESSION_SECRET must have at least 32 characters');
  return createHmac('sha256', secret).update('your-own-filter-v1:' + value).digest('base64url');
}
export function issueSession() {
  const value = String(Math.floor(Date.now() / 1000) + sessionAge);
  return `${value}.${signature(value)}`;
}
export function hasSession(token?: string) {
  if (!token) return false;
  const [expiry, mac, extra] = token.split('.');
  return extra === undefined && !!mac && /^\d{10}$/.test(expiry)
    && Number(expiry) > Date.now() / 1000 && same(mac, signature(expiry));
}
export function cookieOptions(request: NextRequest) {
  return {
    httpOnly: true, sameSite: 'lax' as const, path: '/',
    secure: !!process.env.VERCEL || request.nextUrl.protocol === 'https:'
      || request.headers.get('x-forwarded-proto') === 'https',
  };
}

export class HttpError extends Error {
  constructor(public status: number, message: string) { super(message); }
}

interface LocalLibrary { messages: Message[]; counters: Record<string, number> }
async function getLocal(): Promise<LocalLibrary> {
  try { return JSON.parse(await readFile(recordsPath(), 'utf8')); }
  catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return { messages: [], counters: {} };
    throw error;
  }
}
let localWrites: Promise<unknown> = Promise.resolve();
function updateLocal<T>(change: (state: LocalLibrary) => Promise<T> | T) {
  const next = localWrites.then(async () => {
    const state = await getLocal();
    const result = await change(state);
    const file = recordsPath();
    await mkdir(dirname(file), { recursive: true });
    await writeFile(file + '.tmp', JSON.stringify(state));
    await rename(file + '.tmp', file);
    return result;
  });
  localWrites = next.catch(() => undefined);
  return next;
}
function localId(state: LocalLibrary, category: Category, kind: Message['kind']) {
  const prefix = kind === 'note' && category === 'GN' ? 'NT' : category;
  const max = state.messages.reduce((value, row) =>
    row.id.startsWith(prefix + '-') ? Math.max(value, Number(row.id.split('-')[1])) : value,
  state.counters[prefix] ?? 0);
  state.counters[prefix] = max + 1;
  return prefix + '-' + String(max + 1).padStart(3, '0');
}

export async function listMessages(latest?: number): Promise<Message[]> {
  if (localMode()) {
    const rows = (await getLocal()).messages.sort((a, b) =>
      +new Date(a.created_at) - +new Date(b.created_at)
      || (a.source_order ?? Infinity) - (b.source_order ?? Infinity) || a.uid.localeCompare(b.uid));
    return latest === undefined ? rows : rows.slice(-latest);
  }
  const db = admin();
  if (latest !== undefined) {
    const { data, error } = await db.from('messages').select('*')
      .order('created_at', { ascending: false })
      .order('source_order', { ascending: false, nullsFirst: true })
      .order('uid', { ascending: false }).limit(latest);
    if (error) throw error;
    return (data as Message[]).reverse();
  }
  const rows: Message[] = [];
  const batch = 500;
  for (let from = 0; ; from += batch) {
    const { data, error } = await db.from('messages').select('*')
      .order('created_at').order('source_order', { nullsFirst: false }).order('uid').range(from, from + batch - 1);
    if (error) throw error;
    rows.push(...data as Message[]);
    if (data.length < batch) return rows;
  }
}

export type Draft = Pick<Message, 'uid' | 'kind' | 'category' | 'text' | 'url' | 'file_name' | 'object_path' | 'album'> & { position: number };
export async function createMessages(items: Draft[]) {
  if (localMode()) {
    return updateLocal(async state => {
      const result: Message[] = [];
      for (const { position, ...item } of items) {
        const previous = state.messages.find(row => row.uid === item.uid);
        if (previous) { result.push(previous); continue; }
        if (item.object_path) {
          try { await access(mediaPath(item.object_path)); }
          catch { throw new HttpError(400, 'A photo upload is missing. Try sending again.'); }
        }
        const row = {
          ...item, id: localId(state, item.category, item.kind),
          created_at: new Date(Date.now() + position).toISOString(), source_order: null,
        };
        state.messages.push(row);
        result.push(row);
      }
      return result;
    });
  }
  const { data, error } = await admin().rpc('create_chat_messages', { p_items: items });
  if (error?.message === 'Photo upload is missing') throw new HttpError(400, 'A photo upload is missing. Try sending again.');
  if (error) throw error;
  return data as Message[];
}

export async function editMessage(uid: string, text: string, category: Category) {
  if (localMode()) {
    return updateLocal(state => {
      const row = state.messages.find(item => item.uid === uid);
      if (!row) return undefined;
      if (row.category !== category) {
        const [oldPrefix, oldNumber] = row.id.split('-');
        state.counters[oldPrefix] = Math.max(state.counters[oldPrefix] ?? 0, Number(oldNumber));
        row.id = localId(state, category, row.kind);
      }
      row.category = category;
      row.text = text;
      return row;
    });
  }
  const { data, error } = await admin().rpc('edit_chat_message', { p_uid: uid, p_text: text, p_category: category });
  if (error) throw error;
  return (data as Message[])[0] as Message | undefined;
}

export async function deleteMessage(uid: string) {
  if (localMode()) {
    return updateLocal(state => {
      const index = state.messages.findIndex(item => item.uid === uid);
      if (index < 0) return false;
      state.messages.splice(index, 1);
      return true;
    });
  }
  const db = admin();
  const { data: existing, error: fetchError } = await db.from('messages').select('uid,object_path').eq('uid', uid).maybeSingle();
  if (fetchError) throw fetchError;
  if (!existing) return false;
  const { error } = await db.from('messages').delete().eq('uid', uid);
  if (error) throw error;
  if (existing.object_path) {
    await db.storage.from(bucket).remove([existing.object_path, thumbPath(existing.object_path)]).catch(() => undefined);
  }
  return true;
}

export const photoPath = (batch: string, index: number) => `live/${batch}-${index}.jpg`;
export const thumbPath = (original: string) => `thumb/${original.replace(/\.[a-z]+$/i, '')}.webp`;

export async function uploadPhoto(file: File, path: string) {
  if (file.size < 1 || file.size > 4_000_000) throw new HttpError(400, 'Choose a photo smaller than 4 MB.');
  let original: Buffer;
  let thumb: Buffer;
  try {
    const image = sharp(Buffer.from(await file.arrayBuffer()), { limitInputPixels: 55_000_000 }).rotate();
    const { format } = await image.metadata();
    if (!format || !['jpeg', 'png', 'webp', 'gif', 'heif', 'avif'].includes(format)) throw new Error('Unsupported format');
    [original, thumb] = await Promise.all([
      image.clone().resize({ width: 2600, height: 2600, fit: 'inside', withoutEnlargement: true }).jpeg({ quality: 88 }).toBuffer(),
      image.resize({ width: 680, height: 520, fit: 'inside', withoutEnlargement: true }).webp({ quality: 76 }).toBuffer(),
    ]);
  } catch { throw new HttpError(400, 'This photo could not be opened. Try a JPEG, PNG or WebP image.'); }
  const assets: [string, Buffer, string][] = [
    [path, original, 'image/jpeg'], [thumbPath(path), thumb, 'image/webp'],
  ];
  if (localMode()) {
    await Promise.all(assets.map(async ([name, contents]) => {
      const target = mediaPath(name);
      await mkdir(dirname(target), { recursive: true });
      await writeFile(target, contents, { flag: 'wx' }).catch(error => {
        if (error.code !== 'EEXIST') throw error;
      });
    }));
  } else {
    const storage = admin().storage.from(bucket);
    await Promise.all(assets.map(async ([name, contents, contentType]) => {
      const { error } = await storage.upload(name, contents, { contentType, upsert: false });
      if (error && !/already exists|duplicate/i.test(error.message)) throw error;
    }));
  }
}

export async function getMedia(path: string, thumbnail: boolean, download: boolean) {
  const name = thumbnail && path.endsWith('.jpg') ? thumbPath(path) : path;
  if (localMode()) {
    const data = await readFile(mediaPath(name)).catch(error => {
      if (error.code === 'ENOENT') throw new HttpError(404, 'Attachment unavailable.');
      throw error;
    });
    return new Response(new Uint8Array(data), {
      headers: {
        'Content-Type': name.endsWith('.pdf') ? 'application/pdf' : name.endsWith('.webp') ? 'image/webp' : 'image/jpeg',
        'Content-Disposition': `${download ? 'attachment' : 'inline'}; filename="${name.split('/').at(-1)}"`,
        'Cache-Control': download ? 'private, no-store' : 'private, max-age=604800, stale-while-revalidate=86400',
      },
    });
  }
  const { data, error } = await admin().storage.from(bucket).createSignedUrl(name, 90, download ? { download } : {});
  if (error) throw new HttpError(404, 'Attachment unavailable.');
  return new Response(null, {
    status: 307,
    headers: { Location: data.signedUrl, 'Cache-Control': download ? 'private, no-store' : 'private, max-age=60' },
  });
}
