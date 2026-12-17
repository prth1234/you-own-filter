'use client';

import {
  ArrowDown, ArrowDownToLine, ArrowLeft, ArrowRight, ArrowUpRight, Camera, Check,
  ChevronLeft, ChevronRight, CircleHelp, FileText, Archive as ArchiveIcon, Image as ImageIcon, Link2,
  LockKeyhole, MessageSquare, Minus, Pencil, Plus, Search, Send,
  SlidersHorizontal, X,
} from 'lucide-react';
import { Button } from '@openai/apps-sdk-ui/components/Button';
import { Input } from '@openai/apps-sdk-ui/components/Input';
import {
  Chat as ChatIcon, FileDocument, Images, Link as LinkIcon, Lock, Logout,
  Moon, Pencil as PencilIcon, Search as SearchIcon, Sidebar as SidebarIcon, Sun, X as CloseIcon,
} from '@openai/apps-sdk-ui/components/Icon';
import {
  type DragEvent, type FormEvent, type ReactNode, useEffect, useLayoutEffect, useMemo, useRef, useState,
} from 'react';
import {
  categories, dateLabel, groupMessages, initialMessageLimit, linkLabel, matchesQuery, safeUrl, suggestCategory, timeLabel,
  typeNames, type Category, type Kind, type Message,
} from '../lib/model';

const categoryEntries = Object.entries(categories) as [Category, string][];
const typeOptions = [
  { value: 'all', label: 'All messages', icon: ChatIcon },
  { value: 'image', label: 'Images', icon: Images },
  { value: 'link', label: 'Links / Reels', icon: LinkIcon },
  { value: 'note', label: 'Notes', icon: PencilIcon },
  { value: 'pdf', label: 'PDFs', icon: FileDocument },
] as const;
const initialGroups = 15;
const historyBatch = 24;
const resultBatch = 60;
const media = (message: Message, query = '') => '/api/media/' + message.object_path + query;
const formatCount = new Intl.NumberFormat('en');
const count = (number: number) => formatCount.format(number);
const sorted = (rows: Message[]) => [...rows].sort((a, b) =>
  +new Date(a.created_at) - +new Date(b.created_at)
  || (a.source_order ?? Infinity) - (b.source_order ?? Infinity) || a.uid.localeCompare(b.uid));

async function api<T>(path: string, options?: RequestInit): Promise<T> {
  const response = await fetch('/api/' + path, options);
  const body = await response.json().catch(() => null);
  if (!response.ok) {
    if (response.status === 401 && path !== 'login') window.location.reload();
    throw new Error(body?.error || 'The request failed. Try again.');
  }
  return body as T;
}
function sendJson(path: string, data: unknown, method = 'POST') {
  return api(path, { method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
}
function Brand() {
  return <div className="brand"><span className="brand-icon"><ArchiveIcon size={22} strokeWidth={1.8} /></span><div><strong>Your Own Filter</strong><span>Personal archive</span></div></div>;
}
function ThemeButton({ dark, toggle }: { dark: boolean; toggle: () => void }) {
  const label = dark ? 'Use light theme' : 'Use dark theme';
  return <Button color="secondary" variant="ghost" uniform size="lg" type="button" title={label}
    aria-label={label} onClick={toggle}>{dark ? <Sun /> : <Moon />}</Button>;
}

function Login({ dark, toggle }: { dark: boolean; toggle: () => void }) {
  const [password, setPassword] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError('');
    try { await sendJson('login', { password }); window.location.replace('/'); }
    catch (err) { setError(String((err as Error).message)); setBusy(false); }
  }
  return <main className="login">
    <div className="login-top"><Brand /><ThemeButton dark={dark} toggle={toggle} /></div>
    <form className="login-card" onSubmit={submit}>
      <span className="login-lock"><LockKeyhole size={24} /></span>
      <h1>Your private archive</h1>
      <p>Sign in to open your saved messages and files.</p>
      <label htmlFor="password">Password</label>
      <input id="password" type="password" autoComplete="current-password" autoCapitalize="none"
        required value={password} onChange={event => setPassword(event.target.value)} />
      {error && <p className="error" role="alert">{error}</p>}
      <button className="primary" disabled={busy}>{busy ? 'Signing in…' : 'Open archive'} <ArrowRight size={17} /></button>
    </form>
  </main>;
}

function Dialog({ title, children, close, className = '', onKeyDown }: {
  title: string; children: ReactNode; close: () => void; className?: string;
  onKeyDown?: (event: React.KeyboardEvent<HTMLDialogElement>) => void;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => { ref.current?.showModal(); }, []);
  return <dialog ref={ref} aria-label={title} className={className}
    onCancel={event => { event.preventDefault(); close(); }}
    onClick={event => { if (event.target === ref.current) close(); }} onKeyDown={onKeyDown}>
    {children}
  </dialog>;
}

function Lightbox({ images, uid, setUid, close }: {
  images: Message[]; uid: string; setUid: (uid: string) => void; close: () => void;
}) {
  const [zoom, setZoom] = useState(1);
  const index = images.findIndex(item => item.uid === uid);
  const message = images[index];
  if (!message) return null;
  function move(offset: number) {
    const next = images[index + offset];
    if (next) { setZoom(1); setUid(next.uid); }
  }
  return <Dialog title={`Photo ${message.id}`} className="lightbox" close={close} onKeyDown={event => {
    if (event.key === 'ArrowLeft') move(-1);
    if (event.key === 'ArrowRight') move(1);
  }}>
    <div className="lightbox-body">
      <header><div><strong>{message.id}</strong><span>{categories[message.category]} · {index + 1} of {images.length}</span></div>
        <div className="lightbox-actions">
          <button className="icon-button" title="Zoom out" aria-label="Zoom out" disabled={zoom === 1} onClick={() => setZoom(Math.max(1, zoom - .5))}><Minus size={20} /></button>
          <button className="icon-button" title="Zoom in" aria-label="Zoom in" disabled={zoom === 3} onClick={() => setZoom(Math.min(3, zoom + .5))}><Plus size={20} /></button>
          <a className="icon-button" title="Download photo" aria-label="Download photo" href={media(message, '?download=1')}><ArrowDownToLine size={19} /></a>
          <button className="icon-button" title="Close photo" aria-label="Close photo" onClick={close}><X size={22} /></button>
        </div>
      </header>
      <div className="lightbox-stage">
        <div className="lightbox-scroll" key={uid}>
          <div className="lightbox-image" style={{ width: zoom * 100 + '%', height: zoom * 100 + '%' }}>
            <img src={media(message)} alt={message.text || `Saved photo ${message.id}`}
              onDoubleClick={() => setZoom(zoom === 1 ? 2 : 1)} />
          </div>
        </div>
        <button className="icon-button photo-prev" aria-label="Previous photo" disabled={index === 0} onClick={() => move(-1)}><ChevronLeft /></button>
        <button className="icon-button photo-next" aria-label="Next photo" disabled={index === images.length - 1} onClick={() => move(1)}><ChevronRight /></button>
      </div>
      {message.text && <p>{message.text}</p>}
    </div>
  </Dialog>;
}

function Edit({ message, close, save, aiEnabled }: { message: Message; close: () => void; save: (item: Message) => void; aiEnabled: boolean }) {
  const [text, setText] = useState(message.text);
  const [category, setCategory] = useState(message.category);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError('');
    try { save(await sendJson('messages/' + message.uid, { text, category }, 'PATCH') as Message); }
    catch (err) { setError((err as Error).message); setBusy(false); }
  }
  return <Dialog title={`Edit ${message.id}`} close={() => { if (!busy) close(); }} className="edit-dialog">
    <form onSubmit={submit}>
      <header><div><p className="eyebrow">Edit reference</p><h2>{message.id}</h2></div>
        <button className="icon-button" type="button" aria-label="Close editor" onClick={close} disabled={busy}><X size={19} /></button></header>
      <label htmlFor="edit-category">Category</label>
      <select id="edit-category" value={category} onChange={event => setCategory(event.target.value as Category)}>
        {categoryEntries.map(([code, name]) => <option key={code} value={code}>{name} [{code}]</option>)}
      </select>
      {aiEnabled && <AiSuggestion text={text} kind={message.kind} url={message.url}
        disabled={busy} onPick={setCategory} />}
      {category !== message.category && <p className="field-help">Moving this item assigns the next ID in {categories[category]}.</p>}
      <label htmlFor="edit-note">Tag or note</label>
      <textarea id="edit-note" rows={4} maxLength={8000} value={text} onChange={event => setText(event.target.value)} />
      {error && <p className="error" role="alert">{error}</p>}
      <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save changes'} <Check size={17} /></button>
    </form>
  </Dialog>;
}

function Metadata({ message, edit }: { message: Message; edit: (item: Message) => void }) {
  return <div className="message-meta">
    {message.category !== 'GN' && <span className="category-pill">{categories[message.category]}</span>}
    <time dateTime={message.created_at}>{timeLabel(message.created_at)}</time>
    <button className="icon-button edit-message" aria-label={`Edit ${message.id}`} title="Edit tag or category" onClick={() => edit(message)}><Pencil size={14} /></button>
  </div>;
}

function ExternalCard({ message }: { message: Message }) {
  const url = message.url ? safeUrl(message.url) : null;
  if (!url) return null;
  return <a className="attachment-card" href={url} target="_blank" rel="noreferrer">
    <span className="attachment-icon"><Link2 size={21} /></span>
    <span className="attachment-label"><strong>{linkLabel(url)}</strong><span>{url}</span></span>
    <ArrowUpRight size={18} className="attachment-arrow" />
  </a>;
}

function PdfCard({ message }: { message: Message }) {
  return <div className="pdf-card">
    <a className="attachment-card" href={media(message)} target="_blank" rel="noreferrer">
      <span className="attachment-icon pdf-icon"><FileText size={22} /></span>
      <span className="attachment-label"><strong>{message.file_name || 'PDF attachment'}</strong><span>PDF document</span></span>
    </a>
    <a className="icon-button" aria-label={`Download ${message.id}`} title="Download PDF" href={media(message, '?download=1')}><ArrowDownToLine size={19} /></a>
  </div>;
}

function Bubble({ group, active, edit, open }: {
  group: Message[]; active: string | null; edit: (item: Message) => void; open: (uid: string) => void;
}) {
  const first = group[0];
  const isImage = first.kind === 'image';
  const photoOnly = isImage && group.every(item => !item.text.trim());
  const sharedCaption = group.every(item => item.text === first.text);
  const sharedCategory = group.every(item => item.category === first.category);
  return <article className={`bubble ${isImage ? 'bubble-photo' : ''} ${photoOnly ? 'photo-only' : ''} ${group.length > 1 ? 'bubble-album' : ''} ${group.some(item => item.uid === active) ? 'highlight' : ''}`}>
    {isImage ? <>
      <div className={`photo-grid ${group.length > 1 ? 'album-grid' : ''}`}>
        {group.map(message => <div className={`photo-item ${message.uid === active ? 'photo-highlight' : ''}`} key={message.uid} id={'msg-' + message.uid}>
          <button type="button" className="photo-button" onClick={() => open(message.uid)} aria-label={`Open photo ${message.id}`}>
            <img loading="lazy" src={media(message, '?thumb=1')} alt={message.text || `Saved photo ${message.id}`} />
          </button>
          {group.length > 1 && <div className="album-item-meta">
            {!sharedCategory && message.category !== 'GN' && <span className="category-pill">{categories[message.category]}</span>}
            <time dateTime={message.created_at}>{timeLabel(message.created_at)}</time>
            <button className="icon-button" aria-label={`Edit ${message.id}`} title="Edit tag or category" onClick={() => edit(message)}><Pencil size={13} /></button>
          </div>}
          {!sharedCaption && message.text && <p className="album-caption">{message.text}</p>}
        </div>)}
      </div>
      {sharedCaption && first.text && <p className="message-text">{first.text}</p>}
      {group.length === 1 ? <Metadata message={first} edit={edit} />
        : <div className="album-footer">{sharedCategory && first.category !== 'GN' && <span className="category-pill">{categories[first.category]}</span>}<span>{group.length} photos</span></div>}
    </> : <div id={'msg-' + first.uid}>
      {first.kind === 'link' && <ExternalCard message={first} />}
      {first.kind === 'pdf' && first.object_path && <PdfCard message={first} />}
      {first.text && <p className="message-text">{first.text}</p>}
      <Metadata message={first} edit={edit} />
    </div>}
  </article>;
}

function Result({ message, jump }: { message: Message; jump: (uid: string) => void }) {
  const Icon = message.kind === 'link' ? Link2 : message.kind === 'pdf' ? FileText : MessageSquare;
  return <button className="result" onClick={() => jump(message.uid)} title={`Jump to ${message.id} in chat`}>
    <span className="result-icon">{message.kind === 'image' && message.object_path
      ? <img src={media(message, '?thumb=1')} alt="" loading="lazy" /> : <Icon size={19} />}</span>
    <span className="result-content">
      <span><code>{message.id}</code><span>{categories[message.category]}</span></span>
      <strong>{message.text || message.file_name || (message.url ? linkLabel(safeUrl(message.url) || 'https://example.invalid') : typeNames[message.kind])}</strong>
    </span>
    <time dateTime={message.created_at}>{dateLabel(message.created_at)}</time>
    <ArrowUpRight size={17} />
  </button>;
}

function AiSuggestion({ text, kind, url, disabled, onPick }: {
  text: string; kind: Kind; url: string | null; disabled: boolean; onPick: (category: Category) => void;
}) {
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState('');
  async function suggest() {
    setBusy(true);
    setStatus('');
    try {
      const result = await sendJson('classify', { text, kind, url }) as { category: Category };
      onPick(result.category);
      setStatus('Suggested ' + categories[result.category]);
    } catch (error) { setStatus((error as Error).message); }
    finally { setBusy(false); }
  }
  return <div className="ai-suggestion">
    <Button type="button" color="secondary" variant="ghost" size="sm" disabled={disabled || busy || (!text.trim() && !url)}
      title="Send the note and link domain to OpenAI for a category suggestion" onClick={suggest}>
      {busy ? 'Suggesting…' : 'Suggest with AI'}
    </Button>
    {status && <span role="status">{status}</span>}
  </div>;
}

function CategoryPicker({ value, change, automatic }: {
  value: Category | ''; change: (value: Category | '') => void; automatic?: Category;
}) {
  return <select aria-label="Message category" value={value} onChange={event => change(event.target.value as Category | '')}>
    <option value="">Auto · {categories[automatic || 'GN']}</option>
    {categoryEntries.map(([code, name]) => <option key={code} value={code}>{name} [{code}]</option>)}
  </select>;
}

async function preparePhoto(file: File) {
  if (file.size <= 3_900_000) return file;
  const image = await createImageBitmap(file).catch(() => null);
  if (!image) throw new Error('This photo is too large to send. Export it as a JPEG under 4 MB.');
  try {
    const scale = Math.min(1, 2300 / Math.max(image.width, image.height));
    const canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(image.width * scale));
    canvas.height = Math.max(1, Math.round(image.height * scale));
    canvas.getContext('2d')?.drawImage(image, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, 'image/jpeg', .84));
    if (!blob || blob.size > 3_900_000) throw new Error('This photo is too large to send. Choose a smaller photo.');
    return new File([blob], file.name.replace(/\.[^.]+$/, '') + '.jpg', { type: 'image/jpeg' });
  } finally { image.close(); }
}

function readLink(text: string) {
  const match = /^(https?:\/\/\S+)(?:\s+([\s\S]+))?$/i.exec(text);
  return { url: match ? safeUrl(match[1]) : null, note: match?.[2] || '' };
}

function Composer({ append, aiEnabled }: { append: (messages: Message[]) => void; aiEnabled: boolean }) {
  const [text, setText] = useState('');
  const [link, setLink] = useState('');
  const [showLink, setShowLink] = useState(false);
  const [showCategory, setShowCategory] = useState(false);
  const [selected, setSelected] = useState<Category | ''>('');
  const [photos, setPhotos] = useState<File[]>([]);
  const [busy, setBusy] = useState(false);
  const [status, setStatus] = useState('');
  const [error, setError] = useState('');
  const [drag, setDrag] = useState(false);
  const library = useRef<HTMLInputElement>(null);
  const camera = useRef<HTMLInputElement>(null);
  const body = useRef<HTMLTextAreaElement>(null);
  const linkInput = useRef<HTMLInputElement>(null);
  const batch = useRef<string | null>(null);
  const sends = useRef(false);
  const auto = suggestCategory(text + ' ' + link);
  const pasted = photos.length ? { url: null, note: text } : readLink(text.trim());
  const suggestionURL = link.trim() || pasted.url;
  const photoPreviews = useMemo(() => photos.map(file => URL.createObjectURL(file)), [photos]);
  useEffect(() => () => photoPreviews.forEach(url => URL.revokeObjectURL(url)), [photoPreviews]);
  function resetBatch() { batch.current = null; setError(''); }
  function attach(files: FileList | File[]) {
    if (busy) return;
    resetBatch();
    if (showLink && link.trim()) {
      setError('Send or clear the link before attaching photos.');
      return;
    }
    const accepted = Array.from(files).filter(file => file.type.startsWith('image/') || /\.(jpe?g|png|webp|gif|avif|hei[cf])$/i.test(file.name));
    const available = 12 - photos.length;
    if (accepted.length === 0) { setError('Choose JPG, PNG, WebP or another photo file.'); return; }
    setPhotos(previous => [...previous, ...accepted.slice(0, available)]);
    setShowLink(false);
    if (accepted.length > available) setError('You can attach up to 12 photos per message.');
    else if (accepted.length < files.length) setError('Only photos were attached.');
  }
  function captureDrop(event: DragEvent) {
    event.preventDefault();
    setDrag(false);
    attach(event.dataTransfer.files);
  }

  async function submit(event?: FormEvent) {
    event?.preventDefault();
    if (sends.current || (!text.trim() && !link.trim() && !photos.length)) return;
    const entered = text.trim();
    const extracted = photos.length || link.trim() ? { url: null, note: entered } : readLink(entered);
    const url = link.trim() || extracted.url;
    const caption = extracted.url ? extracted.note : entered;
    const batchId = batch.current ?? crypto.randomUUID();
    batch.current = batchId;
    sends.current = true;
    setBusy(true);
    setError('');
    setStatus(photos.length ? 'Preparing photos…' : 'Sending…');
    try {
      for (const [index, photo] of photos.entries()) {
        setStatus(`Uploading photo ${index + 1} of ${photos.length}…`);
        const form = new FormData();
        form.append('file', await preparePhoto(photo));
        form.append('batch', batchId);
        form.append('index', String(index));
        await api('upload', { method: 'POST', body: form });
      }
      const items = await sendJson('messages', {
        batch: batchId, text: caption, category: selected || auto, link: url,
        files: photos.map(file => file.name.slice(0, 255)),
      }) as Message[];
      setPhotos([]); setText(''); setLink(''); setShowLink(false); setSelected(''); setShowCategory(false);
      resetBatch();
      append(items);
    } catch (err) { setError((err as Error).message); }
    finally { setBusy(false); setStatus(''); sends.current = false; }
  }

  return <form className={`composer ${drag ? 'dragging' : ''}`} onSubmit={submit}
    onDragOver={event => { if (event.dataTransfer.types.includes('Files')) { event.preventDefault(); setDrag(true); } }}
    onDragLeave={event => { if (!event.currentTarget.contains(event.relatedTarget as Node)) setDrag(false); }} onDrop={captureDrop}>
    <div className="composer-inner">
      <input type="file" aria-label="Choose photos" accept="image/*" multiple hidden ref={library}
        onChange={event => { if (event.target.files?.length) attach(event.target.files); event.target.value = ''; }} />
      <input type="file" aria-label="Take a photo" accept="image/*" capture="environment" hidden ref={camera}
        onChange={event => { if (event.target.files?.length) attach(event.target.files); event.target.value = ''; }} />
      {photos.length > 0 && <div className="draft-photos" aria-label="Attached photos">
        {photos.map((photo, index) => <div key={photo.name + index}>
          <img src={photoPreviews[index]} alt={photo.name} />
          <button type="button" aria-label={`Remove photo ${index + 1}`} disabled={busy} onClick={() => {
            resetBatch(); setPhotos(previous => previous.filter((_, position) => index !== position));
          }}><X size={13} /></button>
        </div>)}
      </div>}
      {showLink && <div className="composer-option"><Link2 size={16} /><input aria-label="Website link" type="url" ref={linkInput}
        placeholder="https://…" value={link} disabled={busy} onChange={event => { resetBatch(); setLink(event.target.value); }} />
      <button type="button" className="icon-button" aria-label="Clear link attachment" disabled={busy} onClick={() => { resetBatch(); setLink(''); setShowLink(false); }}><X size={17} /></button></div>}
      {showCategory && <div className="composer-option category-option">
        <SlidersHorizontal size={16} /><CategoryPicker value={selected} automatic={auto}
          change={value => { if (!busy) { resetBatch(); setSelected(value); } }} />
        {aiEnabled && <AiSuggestion text={pasted.url ? pasted.note : text}
          kind={photos.length ? 'image' : suggestionURL ? 'link' : 'note'}
          url={suggestionURL} disabled={busy}
          onPick={value => { if (!sends.current) { resetBatch(); setSelected(value); } }} />}
      </div>}
      {status && <p className="composer-status" role="status">{status}</p>}
      {error && <p className="error" role="alert">{error}</p>}
      <div className="composer-bar">
        <div className="composer-tools">
          <button type="button" className="icon-button" aria-label="Attach photos" title="Attach photos" disabled={busy} onClick={() => library.current?.click()}><ImageIcon size={20} /></button>
          <button type="button" className="icon-button camera-button" aria-label="Open camera" title="Take a photo" disabled={busy} onClick={() => camera.current?.click()}><Camera size={20} /></button>
          <button type="button" className={`icon-button ${showLink ? 'selected-tool' : ''}`} aria-label="Attach a link" title="Attach a link" disabled={busy} onClick={() => {
            if (photos.length) { setError('Send or remove attached photos before adding a link.'); return; }
            setShowLink(true); setTimeout(() => linkInput.current?.focus(), 0);
          }}><Link2 size={20} /></button>
          <button type="button" className={`icon-button ${showCategory ? 'selected-tool' : ''}`} aria-label="Choose message category" title="Choose category" disabled={busy}
            onClick={() => setShowCategory(value => !value)}><SlidersHorizontal size={19} /></button>
        </div>
        <textarea ref={body} aria-label="Write a note or paste a link" placeholder={photos.length ? 'Add a tag or caption…' : 'Write a note or paste a link…'}
          rows={1} maxLength={8000} value={text} disabled={busy} onChange={event => { resetBatch(); setText(event.target.value); }}
          onPaste={event => {
            const images = Array.from(event.clipboardData.files).filter(file => file.type.startsWith('image/'));
            if (images.length) {
              event.preventDefault();
              attach(images);
            }
          }}
          onKeyDown={event => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !event.nativeEvent.isComposing) {
              event.preventDefault(); void submit();
            }
          }} />
        <button type="submit" className="send" title="Send message" aria-label="Send message" disabled={busy || (!text.trim() && !link.trim() && !photos.length)}><Send size={19} /></button>
      </div>
    </div>
  </form>;
}

function Chat({ initialMessages, loadError, dark, toggle, aiEnabled }: {
  initialMessages: Message[]; loadError: boolean; dark: boolean; toggle: () => void; aiEnabled: boolean;
}) {
  const [messages, setMessages] = useState(initialMessages);
  const [query, setQuery] = useState('');
  const [kind, setKind] = useState<Kind | 'all'>('all');
  const [category, setCategory] = useState<Category | 'all'>('all');
  const [timeline, setTimeline] = useState(false);
  const [visible, setVisible] = useState(initialGroups);
  const [matchLimit, setMatchLimit] = useState(resultBatch);
  const [highlight, setHighlight] = useState<string | null>(null);
  const [editing, setEditing] = useState<Message | null>(null);
  const [photo, setPhoto] = useState<string | null>(null);
  const [mobileNav, setMobileNav] = useState(false);
  const [notice, setNotice] = useState('');
  const [newest, setNewest] = useState(true);
  const [failed, setFailed] = useState(loadError);
  const [indexReady, setIndexReady] = useState(!loadError && initialMessages.length < initialMessageLimit);
  const [historyUnavailable, setHistoryUnavailable] = useState(false);
  const feed = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);
  const historyEdge = useRef<HTMLDivElement>(null);
  const resultsEdge = useRef<HTMLDivElement>(null);
  const pendingJump = useRef<string | null>(null);
  const localChanges = useRef(0);
  const wantBottom = useRef(true);
  const previousHeight = useRef<number | null>(null);
  const prependAnchor = useRef<{ id: string; top: number } | null>(null);
  const firstIndexFetched = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const groups = useMemo(() => groupMessages(messages), [messages]);
  const images = useMemo(() => messages.filter(item => item.kind === 'image' && item.object_path), [messages]);
  const counts = useMemo(() => {
    const result: Record<string, number> = { all: messages.length };
    for (const item of messages) {
      result[item.kind] = (result[item.kind] || 0) + 1;
      result[item.category] = (result[item.category] || 0) + 1;
    }
    return result;
  }, [messages]);
  const filtering = !!query.trim() || kind !== 'all' || category !== 'all';
  const showResults = filtering && !timeline;
  const matches = useMemo(() => (filtering ? messages.filter(message =>
    (kind === 'all' || message.kind === kind) && (category === 'all' || message.category === category)
    && matchesQuery(message, query)).reverse() : []), [messages, filtering, kind, category, query]);

  const start = Math.max(0, groups.length - visible);
  const shown = groups.slice(start);

  useLayoutEffect(() => {
    if (showResults && feed.current) feed.current.scrollTop = 0;
  }, [showResults, query, kind, category]);

  useLayoutEffect(() => {
    const current = feed.current;
    if (!current) return;
    const anchor = prependAnchor.current;
    prependAnchor.current = null;
    if (showResults) { previousHeight.current = null; return; }
    if (pendingJump.current) {
      const el = document.getElementById('msg-' + pendingJump.current);
      if (el) {
        el.scrollIntoView({ block: 'center', inline: 'nearest' });
        pendingJump.current = null;
        setNewest(current.scrollHeight - current.scrollTop - current.clientHeight < 160);
      }
      return;
    }
    const anchored = anchor && document.getElementById(anchor.id);
    if (anchored && !wantBottom.current) {
      const top = anchored.getBoundingClientRect().top + current.scrollTop;
      current.scrollTop += top - anchor.top;
      previousHeight.current = null;
    } else if (previousHeight.current !== null) {
      current.scrollTop = current.scrollHeight - previousHeight.current;
      previousHeight.current = null;
    } else if (wantBottom.current) {
      current.scrollTop = current.scrollHeight;
      wantBottom.current = false;
    }
  }, [visible, showResults, messages, highlight, query, kind, category]);

  useEffect(() => {
    const pane = feed.current;
    const edge = showResults ? resultsEdge.current : historyEdge.current;
    if (!pane || !edge) return;
    let expanded = false;
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting || expanded) return;
      expanded = true;
      if (showResults) setMatchLimit(value => value + resultBatch);
      else {
        previousHeight.current = pane.scrollHeight - pane.scrollTop;
        setVisible(value => value + historyBatch);
      }
    }, { root: pane, rootMargin: showResults ? '0px 0px 600px' : '1100px 0px 0px' });
    observer.observe(edge);
    return () => { expanded = true; observer.disconnect(); };
  }, [showResults, start, visible, matchLimit, matches.length]);

  useEffect(() => {
    function shortcuts(event: KeyboardEvent) {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k' && !document.querySelector('dialog[open]')) {
        event.preventDefault();
        search.current?.focus();
      }
      if (event.key === 'Escape') setMobileNav(false);
    }
    window.addEventListener('keydown', shortcuts);
    return () => {
      window.removeEventListener('keydown', shortcuts);
      if (timer.current) clearTimeout(timer.current);
    };
  }, []);

  useEffect(() => {
    let active = true;
    let pending = false;
    let failures = 0;
    let retry: ReturnType<typeof setTimeout> | undefined;
    async function refresh() {
      if (pending || document.visibilityState !== 'visible') return;
      pending = true;
      try {
        const revision = localChanges.current;
        const items = await api<Message[]>('messages', { cache: 'no-store' });
        if (!active) return;
        if (revision !== localChanges.current) {
          retry = setTimeout(refresh, 0);
          return;
        }
        if (!firstIndexFetched.current) {
          const pane = feed.current;
          const first = pane?.querySelector<HTMLElement>('.chat-row [id^="msg-"]');
          if (pane && first) prependAnchor.current = { id: first.id, top: first.getBoundingClientRect().top + pane.scrollTop };
          firstIndexFetched.current = true;
        }
        setMessages(previous => {
          // A slower background request must not remove a send just saved on this device.
          const known = new Set(items.map(item => item.uid));
          const unsynced = previous.filter(item => !known.has(item.uid) && item.source_order === null);
          const combined = sorted([...items, ...unsynced]);
          return JSON.stringify(previous) === JSON.stringify(combined) ? previous : combined;
        });
        failures = 0;
        setFailed(false);
        setIndexReady(true);
        setHistoryUnavailable(false);
      } catch {
        if (!active) return;
        failures++;
        if (failures >= 3) setHistoryUnavailable(true);
        else retry = setTimeout(refresh, 1000 * failures);
      } finally { pending = false; }
    }
    const startup = setTimeout(refresh, 0);
    const interval = setInterval(refresh, 45000);
    document.addEventListener('visibilitychange', refresh);
    return () => {
      active = false;
      clearTimeout(startup);
      clearTimeout(retry);
      clearInterval(interval);
      document.removeEventListener('visibilitychange', refresh);
    };
  }, []);

  function banner(message: string) {
    if (timer.current) clearTimeout(timer.current);
    setNotice(message);
    timer.current = setTimeout(() => setNotice(''), 4500);
  }
  function jump(uid: string) {
    const position = groups.findIndex(group => group.some(message => message.uid === uid));
    if (position < 0) return;
    setVisible(Math.max(initialGroups, groups.length - position + 12));
    pendingJump.current = uid;
    setHighlight(uid);
    setTimeline(true);
    setMobileNav(false);
  }
  function reset() {
    wantBottom.current = true;
    setQuery(''); setKind('all'); setCategory('all'); setTimeline(false); setHighlight(null); setVisible(initialGroups);
    if (feed.current && !showResults) feed.current.scrollTop = feed.current.scrollHeight;
  }
  function selectKind(value: Kind | 'all') {
    if (value === 'all' && category === 'all' && !query.trim()) wantBottom.current = true;
    setKind(value); setMatchLimit(resultBatch); setTimeline(false); setMobileNav(false);
  }
  function selectCategory(value: Category | 'all') {
    if (value === 'all' && kind === 'all' && !query.trim()) wantBottom.current = true;
    setCategory(value); setMatchLimit(resultBatch); setTimeline(false); setMobileNav(false);
  }
  function append(items: Message[]) {
    localChanges.current++;
    const ids = new Set(items.map(item => item.uid));
    reset();
    setMessages(previous => sorted([...previous.filter(item => !ids.has(item.uid)), ...items]));
    banner(items.length > 1 ? `${items.length} photos saved` : `${items[0].id} saved`);
  }
  async function logout() {
    try { await sendJson('logout', {}); window.location.replace('/'); }
    catch { banner('Sign-out failed. Try again.'); }
  }
  return <main className="app-shell">
    {mobileNav && <button aria-label="Close filters" className="mobile-scrim" onClick={() => setMobileNav(false)} />}
    <aside className={`sidebar ${mobileNav ? 'sidebar-open' : ''}`} aria-label="Archive navigation">
      <div className="sidebar-brand"><h1>Your Own Filter</h1>
        <Button color="secondary" variant="ghost" uniform size="lg" className="mobile-close"
          aria-label="Close filters" onClick={() => setMobileNav(false)}><CloseIcon /></Button>
      </div>
      <nav className="side-scroll">
        <p className="section-label">Browse</p>
        <div className="type-nav">{typeOptions.map(({ value, label, icon: Icon }) =>
          <Button key={value} color="secondary" variant="ghost" pill={false} block
            className="nav-row" selected={kind === value} aria-pressed={kind === value} onClick={() => selectKind(value)}>
            <Icon /><span>{label}</span>{indexReady && <small>{count(counts[value] || 0)}</small>}
          </Button>)}</div>
        <div className="category-heading"><p className="section-label">Categories</p>{category !== 'all' &&
          <Button color="secondary" variant="ghost" size="xs" onClick={() => selectCategory('all')}>Clear</Button>}</div>
        <div className="category-nav">{categoryEntries.map(([code, name]) =>
          <Button key={code} color="secondary" variant="ghost" pill={false} block
            className="nav-row" selected={category === code} aria-pressed={category === code}
            onClick={() => selectCategory(category === code ? 'all' : code)}>
            <code>{code}</code><span>{name}</span>{indexReady && <small>{count(counts[code] || 0)}</small>}
          </Button>)}</div>
      </nav>
      <div className="sidebar-footer"><span><Lock /> Private archive</span>
        <Button color="secondary" variant="ghost" uniform size="lg" title="Sign out" aria-label="Sign out" onClick={logout}><Logout /></Button>
      </div>
    </aside>
    <section className="chat" aria-label="Personal archive chat">
      <header className="chat-header">
        <Button color="secondary" variant="ghost" uniform size="lg" className="mobile-menu" aria-label="Browse filters"
          aria-expanded={mobileNav} onClick={() => setMobileNav(true)}><SidebarIcon /></Button>
        <Input className="search" id="archive-search" ref={search} type="search" role="searchbox" variant="soft" pill size="xl"
          value={query} placeholder="Search messages…" aria-label="Search messages"
          startAdornment={<SearchIcon className="search-icon" aria-hidden="true" />}
          endAdornment={query
            ? <Button color="secondary" variant="ghost" size="xs" uniform title="Clear search" aria-label="Clear search" onClick={() => {
              if (kind === 'all' && category === 'all') wantBottom.current = true;
              setQuery(''); setTimeline(false); search.current?.focus();
            }}><CloseIcon /></Button>
            : <kbd>⌘ K</kbd>}
          onChange={event => {
            if (!event.target.value.trim() && kind === 'all' && category === 'all') wantBottom.current = true;
            setQuery(event.target.value); setTimeline(false); setMatchLimit(resultBatch);
          }}
          onKeyDown={event => {
            if (event.key === 'Enter' && matches.length) jump(matches[0].uid);
            if (event.key === 'Escape' && query) {
              if (kind === 'all' && category === 'all') wantBottom.current = true;
              setQuery(''); setTimeline(false);
            }
          }} />
        <ThemeButton dark={dark} toggle={toggle} />
      </header>
      {filtering && <div className="filter-strip">
        {timeline ? <button onClick={() => { setTimeline(false); setHighlight(null); }}><ArrowLeft size={16} /> Back to matches</button>
          : <strong>{indexReady ? `${count(matches.length)} ${matches.length === 1 ? 'match' : 'matches'}` : historyUnavailable ? 'Results from recent messages' : 'Searching archive…'}</strong>}
        <div>{kind !== 'all' && <span>{typeNames[kind]}</span>}{category !== 'all' && <span>{categories[category]}</span>}</div>
        <button className="clear-filters" onClick={reset}>Clear <X size={15} /></button>
      </div>}
      <div className={`feed ${showResults ? 'feed-results' : ''}`} ref={feed} onScroll={event => {
        const pane = event.currentTarget;
        if (!showResults) setNewest(pane.scrollHeight - pane.scrollTop - pane.clientHeight < 160);
      }}>
        {failed && <div className="empty-state"><CircleHelp size={27} /><h2>The archive is unavailable</h2>
          <p>Try refreshing the page.</p><button className="secondary" onClick={() => window.location.reload()}>Refresh</button></div>}
        {!failed && (showResults ? <div className="result-list">
          {matches.length === 0 ? indexReady
            ? <div className="empty-state"><Search size={24} /><h2>No matches</h2><p>Try another search or clear a filter.</p></div>
            : <p className="history-status" role="status">{historyUnavailable ? 'Full archive unavailable. Retrying automatically.' : 'Looking through older messages…'}</p>
            : <>{matches.slice(0, matchLimit).map(item => <Result key={item.uid} message={item} jump={jump} />)}
              {matches.length > matchLimit && <div className="scroll-edge" ref={resultsEdge} aria-hidden="true" />}</>}
        </div> : <div className="conversation">
          {start > 0 && <div className="scroll-edge" ref={historyEdge} aria-hidden="true" />}
          {start === 0 && historyUnavailable && !indexReady && <p className="history-status" role="status">Older messages are temporarily unavailable. Retrying automatically.</p>}
          {indexReady && !messages.length && <div className="empty-state"><MessageSquare size={28} /><h2>Start your archive</h2><p>Send a photo, link, or note to yourself.</p></div>}
          {shown.map((group, index) => {
            const first = group[0];
            const day = dateLabel(first.created_at);
            return <div key={first.uid} className="chat-row">
              {(!index || dateLabel(shown[index - 1][0].created_at) !== day) && <div className="date-divider"><span>{day}</span></div>}
              <Bubble group={group} active={highlight} edit={setEditing} open={setPhoto} />
            </div>;
          })}
        </div>)}
      </div>
      {!showResults && !newest && <button className="jump-latest" onClick={() => {
        if (feed.current) feed.current.scrollTop = feed.current.scrollHeight;
      }} aria-label="Jump to latest" title="Jump to latest"><ArrowDown size={17} /></button>}
      {notice && <div className="toast" role="status"><Check size={16} />{notice}</div>}
      <Composer append={append} aiEnabled={aiEnabled} />
    </section>
    {photo && <Lightbox images={images} uid={photo} setUid={setPhoto} close={() => setPhoto(null)} />}
    {editing && <Edit message={editing} aiEnabled={aiEnabled} close={() => setEditing(null)} save={item => {
      localChanges.current++;
      setMessages(previous => previous.map(row => row.uid === item.uid ? item : row));
      setEditing(null); banner(`${item.id} updated`);
    }} />}
  </main>;
}

export default function Archive({ signedIn, initialMessages, loadError, aiEnabled }: {
  signedIn: boolean; initialMessages: Message[]; loadError: boolean; aiEnabled: boolean;
}) {
  const [dark, setDark] = useState(false);
  useEffect(() => {
    const saved = localStorage.getItem('archive-theme');
    if (saved) setDark(saved === 'dark');
    else setDark(window.matchMedia('(prefers-color-scheme: dark)').matches);
  }, []);
  const toggle = () => {
    setDark(!dark);
    localStorage.setItem('archive-theme', dark ? 'light' : 'dark');
  };
  return <div className={`theme ${dark ? 'dark' : ''}`} data-theme={dark ? 'dark' : 'light'}>{signedIn
    ? <Chat initialMessages={initialMessages} loadError={loadError} aiEnabled={aiEnabled} dark={dark} toggle={toggle} />
    : <Login dark={dark} toggle={toggle} />}</div>;
}
