# Your Own Filter

**Turn the things you save for later into an archive you can actually search.**

A private, self-hosted web app for notes, links, photos, and PDFs. Import a WhatsApp export, then use the same chat-style timeline to save new things. Find something by its words, reference ID, category, or file type. Use it for reading lists, personal research, trip planning, recipes, project ideas, or whatever you already message to yourself.

---

## What you can do

- **Import a WhatsApp export** from iOS or Android. Keep the conversation order, supported photos, PDFs, links, and multiline notes.
- **Search the whole archive.** Search by words, exact reference ID, or phone number. Open a result to jump to its original place in the timeline.
- **Browse and filter.** Filter by notes, photos, links, PDFs, and general-purpose categories. Older history loads as you scroll. The **Latest** button takes you back to the bottom.
- **Keep saving.** Drop photos into the composer, paste a link, or write a note. Edit an item's category or caption later.
- **Get category suggestions.** Use local keyword suggestions or enable optional OpenAI suggestions. You can review and change a suggested category before saving.
- **Use it on desktop or phone.** The password-protected website supports light and dark themes. On iPhone, Safari can add the site to your Home Screen.

## Run it locally

Use Node.js 22. From a fresh checkout:

```sh
npm ci
cp .env.example .env.local
```

In `.env.local`, set `STORAGE_MODE=local`, choose a strong `LOCAL_PASSWORD`, and set `SESSION_SECRET` to the output of `openssl rand -hex 32`.

```sh
npm run dev -- --hostname 127.0.0.1
```

Open [http://127.0.0.1:3000](http://127.0.0.1:3000) and sign in with your local password. You can start with an empty archive. In local mode, messages and files persist in `.local-data/`. Back up that directory to retain new saves.

## Import your WhatsApp saves

Export a chat from WhatsApp. Choose **Include media** to import attachments. Unzip it to a private directory such as `export/`. Use the folder containing the exported chat text and attachments.

```sh
npm run seed -- --source ./export --target local --date-order DMY --utc-offset +01:00 --dry-run
npm run seed -- --source ./export --target local --date-order DMY --utc-offset +01:00
```

Choose the export's date order (`DMY`, `MDY`, or `YMD`) and UTC offset. The importer applies one offset to the whole export. Split exports that require different offsets into separate archive instances if the original time across a daylight-saving transition matters. Set `NEXT_PUBLIC_ARCHIVE_TIME_ZONE` to an IANA name such as `Europe/London` to display timestamps in your preferred zone. The display defaults to UTC.

- If there are several text files, use `--chat /path/to/_chat.txt`.
- If a supported attachment remains in the original ZIP, supply `--zip /path/to/export.zip`. Supported images and PDFs open in the timeline. Missing files and other attachment types remain represented by text.
- A normalized `whatsapp_chat_table.csv` also works. Its columns are `Source_Date,ID,Type,Category,Text_Tag_Notes,URL,Tagged_Filename,Original_Filename`. Use the codes or labels in [the category list](lib/categories.json).
- Import one export into a fresh archive. Retrying the same export skips existing timeline rows and preserves edits. The importer reads an export you provide and does not maintain a live connection to WhatsApp.

## Enable optional AI categorization

Set a server-side `OPENAI_API_KEY` in `.env.local`. `OPENAI_MODEL` defaults to `gpt-4.1-mini`. Use **Suggest with AI** in the composer or an item's editor. To request suggestions during an import, explicitly add `--ai` to the import command. An import with `--dry-run` makes no AI requests.

The classifier sends the item's note or caption, item type, and link domain to OpenAI. Full URLs in the text are replaced before sending. It sends no photo or PDF bytes. The API request sets `store: false`. OpenAI API usage may incur charges. Without an API key, the rest of the archive works using keyword suggestions and manual categories. [OpenAI Responses API](https://developers.openai.com/api/reference/resources/responses/methods/create)

## Deploy for cross-device use

The hosted setup uses Vercel, Supabase Postgres, and a private Supabase Storage bucket. It is a **single-owner archive**. Each person deploys an instance and imports their own data.

1. Create a Supabase project. Run [`supabase/schema.sql`](supabase/schema.sql) in its SQL Editor.
2. Create one confirmed owner in **Authentication → Users**, then disable new sign-ups. Set `OWNER_EMAIL` to that user's email. The app's sign-in screen asks for that user's password.
3. Set `STORAGE_MODE=supabase`, `SESSION_SECRET`, `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SECRET_KEY`, and `OWNER_EMAIL`. See [`.env.example`](.env.example). Add the same settings to the Vercel project's production environment.
4. Run the import locally with `--target supabase`, with the Supabase credentials in your local environment.
5. From this directory, run `npx vercel login`, `npx vercel link`, and `npx vercel --prod`. Open the HTTPS deployment, test sign-in, and check that assets require an active session.

Media stays in a private bucket. Attachment requests are checked by the app and receive a short-lived signed URL. Keep the Supabase secret key, OpenAI key, real exports, and `.local-data/` out of version control. Save only conversations and files you're authorized to store.

## Code map

| Path | Purpose |
| --- | --- |
| `app/` and `components/` | Next.js pages, chat UI, filtering, composer, private API |
| `lib/` | Categories, keyword suggestions, optional AI, storage, and auth |
| `scripts/whatsapp.mjs` and `scripts/seed.mjs` | WhatsApp parser, media import, and optional bulk categorization |
| `supabase/schema.sql` | Private storage, archive tables, and sequential IDs |

Run `npm run check` for TypeScript checks and `npm run build` for a production build.
