import { NextRequest, NextResponse } from 'next/server';
import { classifyCategory } from '../../../lib/classify.mjs';
import { categories, initialMessageLimit, safeUrl, type Category } from '../../../lib/model';
import {
  cookieName, cookieOptions, createMessages, deleteMessage, editMessage, getMedia, hasSession, HttpError,
  issueSession, listMessages, photoPath, sessionAge, signIn, uploadPhoto, type Draft,
} from '../../../lib/server';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';
type Context = { params: Promise<{ route: string[] }> };
const noStore = { 'Cache-Control': 'private, no-store' };
const uuid = /^[\da-f]{8}-[\da-f]{4}-[\da-f]{4}-[\da-f]{4}-[\da-f]{12}$/i;

function json(value: unknown, status = 200) {
  return NextResponse.json(value, { status, headers: noStore });
}
function fail(error: unknown) {
  if (error instanceof HttpError) return json({ error: error.message }, error.status);
  if (error instanceof SyntaxError) return json({ error: 'Invalid request.' }, 400);
  console.error('Archive request failed', error instanceof Error ? error.name : 'Backend error');
  return json({ error: 'The archive is temporarily unavailable. Try again shortly.' }, 500);
}
function authorize(request: NextRequest) {
  if (!hasSession(request.cookies.get(cookieName)?.value)) throw new HttpError(401, 'Sign in to open your archive.');
}
function sameOrigin(request: NextRequest) {
  const origin = request.headers.get('origin');
  if (!origin || new URL(origin).host !== request.headers.get('host') || request.headers.get('sec-fetch-site') === 'cross-site') {
    throw new HttpError(403, 'Open the archive directly to make changes.');
  }
}
function category(value: unknown): Category {
  if (typeof value !== 'string' || !Object.hasOwn(categories, value)) throw new HttpError(400, 'Choose a valid category.');
  return value as Category;
}
function note(value: unknown) {
  if (typeof value !== 'string' || value.length > 8000) throw new HttpError(400, 'Keep notes under 8,000 characters.');
  return value.trim();
}

export async function GET(request: NextRequest, { params }: Context) {
  try {
    authorize(request);
    const [action, folder, name, extra] = (await params).route;
    if (action === 'messages' && !folder) {
      const latest = request.nextUrl.searchParams.has('recent') ? initialMessageLimit : undefined;
      return json(await listMessages(latest));
    }
    if (action === 'media' && !extra && (
      (folder === 'seed' && /^[A-Z]{2}-\d{3,}\.(jpg|pdf)$/.test(name ?? ''))
      || (folder === 'live' && /^[\da-f-]{36}-(?:[0-9]|1[01])\.jpg$/i.test(name ?? ''))
    )) {
      return await getMedia(`${folder}/${name}`, request.nextUrl.searchParams.has('thumb'), request.nextUrl.searchParams.has('download'));
    }
    return json({ error: 'Not found.' }, 404);
  } catch (error) { return fail(error); }
}

export async function POST(request: NextRequest, { params }: Context) {
  try {
    sameOrigin(request);
    const [action, extra] = (await params).route;
    if (extra) return json({ error: 'Not found.' }, 404);
    if (action === 'login') {
      if (Number(request.headers.get('content-length')) > 4096) throw new HttpError(400, 'Invalid password.');
      const { password } = await request.json();
      const client = request.headers.get('cf-connecting-ip')?.slice(0, 64) ?? 'local';
      if (typeof password !== 'string' || password.length > 1024 || !await signIn(password, client)) {
        throw new HttpError(401, 'That password did not match.');
      }
      const response = json({ ok: true });
      response.cookies.set(cookieName, issueSession(), { ...cookieOptions(request), maxAge: sessionAge });
      return response;
    }
    if (action === 'logout') {
      const response = json({ ok: true });
      response.cookies.set(cookieName, '', { ...cookieOptions(request), maxAge: 0 });
      response.headers.set('Clear-Site-Data', '"cache"');
      return response;
    }
    authorize(request);
    if (action === 'classify') {
      if (!process.env.OPENAI_API_KEY) throw new HttpError(503, 'AI suggestions are disabled.');
      const { text: input, kind, url } = await request.json();
      const text = note(input);
      if (!['image', 'link', 'note', 'pdf'].includes(kind)) throw new HttpError(400, 'Choose a valid item type.');
      const link = typeof url === 'string' && url.length <= 4096 ? safeUrl(url) : null;
      const hostname = link ? new URL(link).hostname : undefined;
      try {
        return json({ category: await classifyCategory({ text, kind, hostname }) });
      } catch {
        throw new HttpError(502, 'AI suggestions are temporarily unavailable. You can still choose a category.');
      }
    }
    if (action === 'upload') {
      if (Number(request.headers.get('content-length')) > 4_050_000) throw new HttpError(400, 'Choose a photo smaller than 4 MB.');
      const form = await request.formData();
      const batch = form.get('batch');
      const index = form.get('index');
      const file = form.get('file');
      if (typeof batch !== 'string' || !uuid.test(batch) || typeof index !== 'string'
        || !/^(?:[0-9]|1[01])$/.test(index) || !(file instanceof File)) throw new HttpError(400, 'Invalid photo.');
      await uploadPhoto(file, photoPath(batch, Number(index)));
      return json({ ok: true });
    }
    if (action === 'messages') {
      const { batch, text: input, category: chosen, link, files, album: requestedAlbum } = await request.json();
      if (typeof batch !== 'string' || !uuid.test(batch) || !Array.isArray(files) || files.length > 12
        || files.some(file => typeof file !== 'string' || !file.length || file.length > 255)) {
        throw new HttpError(400, 'Invalid message.');
      }
      if (requestedAlbum !== undefined && requestedAlbum !== null && (typeof requestedAlbum !== 'string' || !requestedAlbum.length || requestedAlbum.length > 128)) {
        throw new HttpError(400, 'Invalid album identifier.');
      }
      const text = note(input);
      const url = typeof link === 'string' && link.length <= 4096 ? safeUrl(link) : null;
      if (link && !url) throw new HttpError(400, 'Enter a valid website link.');
      if (files.length && url) throw new HttpError(400, 'Send links and photos separately.');
      if (!files.length && !url && !text) throw new HttpError(400, 'Write a note, paste a link, or attach photos.');
      const selected = category(chosen);
      const albumId = typeof requestedAlbum === 'string' ? requestedAlbum : (files.length > 1 ? batch : null);
      const drafts: Draft[] = (files.length ? files : [null]).map((file, index) => ({
        uid: `${batch}-${index}`, position: index, kind: file ? 'image' : url ? 'link' : 'note',
        category: selected, text, url, file_name: file, object_path: file ? photoPath(batch, index) : null,
        album: file ? albumId : null,
      }));
      return json(await createMessages(drafts), 201);
    }
    return json({ error: 'Not found.' }, 404);
  } catch (error) { return fail(error); }
}

export async function PATCH(request: NextRequest, { params }: Context) {
  try {
    sameOrigin(request);
    authorize(request);
    const [action, uid, extra] = (await params).route;
    if (action !== 'messages' || !uid || extra) return json({ error: 'Not found.' }, 404);
    const body = await request.json();
    const item = await editMessage(uid, note(body.text), category(body.category));
    return item ? json(item) : json({ error: 'Message not found.' }, 404);
  } catch (error) { return fail(error); }
}

export async function DELETE(request: NextRequest, { params }: Context) {
  try {
    sameOrigin(request);
    authorize(request);
    const [action, uid, extra] = (await params).route;
    if (action !== 'messages' || !uid || extra) return json({ error: 'Not found.' }, 404);
    const deleted = await deleteMessage(uid);
    return deleted ? json({ ok: true }) : json({ error: 'Message not found.' }, 404);
  } catch (error) { return fail(error); }
}
