import { mkdir, mkdtemp, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import sharp from 'sharp';

const directory = await mkdtemp(join(tmpdir(), 'own-filter-ios-test-'));
const media = join(directory, 'media');
await mkdir(join(media, 'seed'), { recursive: true });
const photo = await sharp({
  create: { width: 400, height: 300, channels: 3, background: '#7e8994' },
}).jpeg().toBuffer();
const messages = Array.from({ length: 160 }, (_, index) => {
  const id = `WK-${String(index + 1).padStart(3, '0')}`;
  return {
    uid: `seed-${id}`, id, kind: 'image', category: 'WK',
    text: index % 3 === 2 ? 'Captioned fixture photo' : '', url: null,
    file_name: `${id}.jpg`, object_path: `seed/${id}.jpg`,
    created_at: new Date(Date.UTC(2026, 0, 1, 0, index * 15)).toISOString(),
    album: null, source_order: index,
  };
});
await Promise.all(messages.map(({ object_path }) => writeFile(join(media, object_path), photo)));
await writeFile(join(directory, 'messages.json'), JSON.stringify({ messages, counters: { WK: messages.length } }));
console.log(directory);
