import { basename } from 'node:path';
import { suggestByKeyword } from '../lib/taxonomy.mjs';

const timestamp = /^(?:\[)?(\d{1,4}[\/.-]\d{1,2}[\/.-]\d{1,4}),?\s+(\d{1,2}:\d{2}(?::\d{2})?)(?:\s*([AP]\.?M\.?))?(?:\]\s*|\s+[-–]\s+)(.*)$/i;
const attachment = /^<attached:\s*(.+?)>|^(.+?)\s*\(file attached\)$/i;

export function parseTime(day, time, meridiem, order, offset) {
  const fields = Object.fromEntries(order.split('').map((key, index) => [key, day.split(/[\/.-]/)[index]]));
  const [hour, minute, second = 0] = time.split(':').map(Number);
  let year = Number(fields.Y);
  if (fields.Y.length === 2) year += 2000;
  const month = Number(fields.M);
  const date = Number(fields.D);
  const validClock = meridiem ? hour >= 1 && hour <= 12 : hour <= 23;
  if (year < 2000 || month < 1 || month > 12 || date < 1 || date > new Date(Date.UTC(year, month, 0)).getUTCDate()
      || !validClock || minute > 59 || second > 59) {
    throw new Error('Invalid date in export. Check --date-order DMY, MDY or YMD.');
  }
  const h = meridiem ? (hour % 12) + (/^p/i.test(meridiem) ? 12 : 0) : hour;
  const pad = number => String(number).padStart(2, '0');
  return new Date(`${year}-${pad(month)}-${pad(date)}T${pad(h)}:${pad(minute)}:${pad(second)}${offset}`).toISOString();
}

export function parseChat(contents, order, offset) {
  const messages = [];
  let pending;
  for (const source of contents.split(/\r?\n/)) {
    const line = source.replace(/[\u200e\u200f\u202a-\u202e\u2066-\u2069\ufeff]/g, '');
    const match = timestamp.exec(line);
    if (!match) {
      if (pending) pending.text += '\n' + line;
      continue;
    }
    pending = undefined;
    const [, day, clock, meridiem, payload] = match;
    const delimiter = payload.indexOf(': ');
    if (delimiter < 1 || /^https?:\/\//i.test(payload)) continue;
    pending = { createdAt: parseTime(day, clock, meridiem, order, offset), text: payload.slice(delimiter + 2) };
    messages.push(pending);
  }
  return messages.map(({ createdAt, text: body }, position) => {
    const text = body.trim();
    const [first, ...rest] = text.split('\n');
    const attached = attachment.exec(first);
    const file = attached?.[1] || attached?.[2];
    const fileName = file && file === basename(file) && !file.includes('\\') ? file : null;
    const extension = fileName?.split('.').at(-1)?.toLowerCase();
    const mediaType = extension === 'pdf' ? 'pdf' : ['jpg','jpeg','png','webp','gif','avif','heic','heif'].includes(extension) ? 'image' : null;
    const url = text.match(/https?:\/\/[^\s<>]+/i)?.[0]?.replace(/[.,!?;)\]]+$/, '') || null;
    const kind = mediaType || (url ? 'link' : 'note');
    const caption = mediaType ? rest.join('\n').trim() : text;
    const category = suggestByKeyword(caption + ' ' + (url || ''));
    const id = 'IM-' + String(position + 1).padStart(4, '0');
    return {
      attachment: mediaType && fileName ? fileName : null,
      message: {
        uid: 'seed-' + id, id, category: mediaType === 'pdf' && category === 'GN' ? 'DC' : category,
        kind, text: caption, url, file_name: fileName,
        object_path: mediaType ? 'seed/' + id + (mediaType === 'pdf' ? '.pdf' : '.jpg') : null,
        created_at: createdAt, album: null, source_order: position,
      },
    };
  });
}
