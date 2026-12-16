import categories from './categories.json';
import { suggestByKeyword } from './taxonomy.mjs';

export const initialMessageLimit = 64;

export { categories };
export type Category = keyof typeof categories;
export type Kind = 'image' | 'link' | 'note' | 'pdf';

export interface Message {
  uid: string;
  id: string;
  kind: Kind;
  category: Category;
  text: string;
  url: string | null;
  file_name: string | null;
  object_path: string | null;
  created_at: string;
  album: string | null;
  source_order: number | null;
}

export const typeNames: Record<Kind, string> = { image: 'Images', link: 'Links / Reels', note: 'Notes', pdf: 'PDFs' };
const timeZone = process.env.NEXT_PUBLIC_ARCHIVE_TIME_ZONE || 'UTC';
const dateFormat = new Intl.DateTimeFormat('en-GB', { timeZone, day: 'numeric', month: 'short', year: 'numeric' });
const timeFormat = new Intl.DateTimeFormat('en-GB', { timeZone, hour: 'numeric', minute: '2-digit', hour12: true });
export const dateLabel = (time: string) => dateFormat.format(new Date(time));
export const timeLabel = (time: string) => timeFormat.format(new Date(time));

export function safeUrl(value: string) {
  try {
    const url = new URL(value);
    if (['https:', 'http:'].includes(url.protocol) && !url.username && !url.password) return url.href;
  } catch {}
  return null;
}

export function linkLabel(value: string) {
  const url = new URL(value);
  const host = url.hostname.replace(/^www\./, '');
  if (host === 'instagram.com') return url.pathname.startsWith('/reel') ? 'Instagram Reel' : 'Instagram';
  if (host === 'youtube.com' || host === 'youtu.be') return 'YouTube';
  if (host === 'flipkart.com' || host === 'dl.flipkart.com') return 'Flipkart';
  return host;
}

export function suggestCategory(text: string): Category {
  return suggestByKeyword(text) as Category;
}

const normalize = (text: string) => text.normalize('NFKC').toLowerCase().replace(/\s+/g, ' ').trim();

export function matchesQuery(message: Message, query: string) {
  const term = normalize(query);
  if (!term) return true;
  if (/^[a-z]{2}\s*-\s*\d+$/.test(term)) return normalize(message.id) === term.replace(/\s/g, '');
  const fields = [message.id, message.text, message.url, message.file_name, categories[message.category]].filter(Boolean).join(' ');
  if (normalize(fields).includes(term)) return true;
  return /^\+?[\d ()-]{7,}$/.test(term) && message.text.replace(/\D/g, '').includes(term.replace(/\D/g, ''));
}

export function groupMessages(messages: Message[]) {
  const groups: Message[][] = [];
  for (const message of messages) {
    const group = groups.at(-1);
    const first = group?.[0];
    const last = group?.at(-1);
    const nearby = first && last
      && Number(new Date(message.created_at)) - Number(new Date(last.created_at)) <= 3000
      && Number(new Date(message.created_at)) - Number(new Date(first.created_at)) <= 12000;
    const sameAlbum = first && (message.album ? message.album === first.album
      : !first.album && nearby && message.category === first.category && message.text === first.text);
    if (group && first?.kind === 'image' && message.kind === 'image' && sameAlbum
      && dateLabel(first.created_at) === dateLabel(message.created_at) && group.length < 12) {
      group.push(message);
    } else {
      groups.push([message]);
    }
  }
  return groups;
}
