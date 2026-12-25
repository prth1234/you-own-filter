'use client';

import {
  ArrowDown, ArrowDownToLine, ArrowLeft, ArrowRight, ArrowUp, ArrowUpRight, Camera, Check,
  ChevronLeft, ChevronRight, CircleHelp, Ellipsis, FileText, Image as ImageIcon, Link2,
  ListFilter, LockKeyhole, LogOut, MessageSquare, Minus, Pencil, Plus, RefreshCw, Search,
  SlidersHorizontal, Trash2, X,
} from 'lucide-react';
import { Button } from '@openai/apps-sdk-ui/components/Button';
import { Input } from '@openai/apps-sdk-ui/components/Input';
import {
  Chat as ChatIcon, FileDocument, Images, Link as LinkIcon, Lock, Logout,
  Moon, Pencil as PencilIcon, Search as SearchIcon, Sun, X as CloseIcon,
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
const initialGroups = 32;
const historyBatch = 36;
const resultBatch = 60;
const media = (message: Message, query = '') => '/api/media/' + message.object_path + query;
const formatCount = new Intl.NumberFormat('en');
const count = (number: number) => formatCount.format(number);
const sorted = (rows: Message[]) => [...rows].sort((a, b) =>
  +new Date(a.created_at) - +new Date(b.created_at)
  || (a.source_order ?? Infinity) - (b.source_order ?? Infinity) || a.uid.localeCompare(b.uid));

function simulatedProgressCurve(maxMs: number, elapsedMs: number) {
  const pMax = 96.5;
  const p1 = 35;
  const initialRate = 300 / maxMs;
  const t1 = p1 / initialRate;
  if (elapsedMs <= t1) return Math.max(8, initialRate * elapsedMs);
  const remaining = Math.max(1, maxMs - t1);
  const exponent = -4 * ((elapsedMs - t1) / remaining);
  return Math.min(pMax, p1 + (pMax - p1) * (1 - Math.exp(exponent)));
}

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
function uploadWithProgress(form: FormData, onProgress: (fraction: number) => void): Promise<void> {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open('POST', '/api/upload');
    xhr.upload.onprogress = event => {
      if (event.lengthComputable && event.total > 0) {
        onProgress(Math.min(1, event.loaded / event.total));
      }
    };
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) {
        onProgress(1);
        resolve();
        return;
      }
      if (xhr.status === 401) window.location.reload();
      let message = 'The request failed. Try again.';
      try {
        const parsed = JSON.parse(xhr.responseText);
        if (parsed?.error) message = parsed.error;
      } catch { /* ignore */ }
      reject(new Error(message));
    };
    xhr.onerror = () => reject(new Error('Network error while uploading photo.'));
    xhr.send(form);
  });
}

function HouseLogo({ size = 24 }: { size?: number }) {
  const y0 = 38;
  const y1 = 104;
  const rows = 5;
  const step = (y1 - y0) / rows;
  return <svg viewBox="0 0 120 120" width={size} height={size} aria-hidden="true" style={{ display: 'block' }}>
    <path d="M16 106 V36 H36 V16 H84 V36 H104 V106" fill="none" stroke="currentColor" strokeWidth="6.5" strokeLinejoin="miter" strokeLinecap="square" />
    <line x1="36" y1="36" x2="36" y2="106" stroke="currentColor" strokeWidth="6.5" strokeLinecap="square" />
    <line x1="84" y1="36" x2="84" y2="106" stroke="currentColor" strokeWidth="6.5" strokeLinecap="square" />
    <rect x="49.5" y="36.5" width="21" height="69.5" fill="none" stroke="currentColor" strokeWidth="5.5" strokeLinejoin="miter" />
    {Array.from({ length: rows }, (_, i) => {
      const a = y0 + i * step;
      const b = y0 + (i + 1) * step;
      return <g key={i}>
        <line x1="51" y1={a} x2="69" y2={b} stroke="currentColor" strokeWidth="2.6" strokeLinecap="square" />
        <line x1="69" y1={a} x2="51" y2={b} stroke="currentColor" strokeWidth="2.6" strokeLinecap="square" />
      </g>;
    })}
  </svg>;
}

function Brand() {
  return <div className="brand"><span className="brand-icon brand-icon-clean"><HouseLogo size={26} /></span><div><strong>Your Own Filter</strong><span>Personal archive</span></div></div>;
}
function ThemeButton({ dark, toggle }: { dark: boolean; toggle: () => void }) {
  const label = dark ? 'Use light theme' : 'Use dark theme';
  return <Button color="secondary" variant="ghost" uniform size="lg" type="button" title={label}
    aria-label={label} onClick={toggle}>{dark ? <Sun /> : <Moon />}</Button>;
}

function SendProgressBar({ progress, active }: { progress: number; active: boolean }) {
  const clamped = Math.min(100, Math.max(4, progress));
  return <div className="send-progress-track" role="progressbar" aria-label="Upload progress"
    aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round(clamped)}>
    <div className={`send-progress-fill ${active ? 'send-progress-active' : ''}`} style={{ width: `${clamped}%` }} />
  </div>;
}

function DitherSkeleton() {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const canvas = ref.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;
    const bayer = (x: number, y: number) => {
      let v = 0;
      for (let i = 0; i < 3; i++) v = (v << 2) | ((((x >> i) & 1) ^ ((y >> i) & 1)) << 1) | ((y >> i) & 1);
      return (v + 0.5) / 64;
    };
    const cell = 5;
    let frame = 0;
    let last = 0;
    const reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    const draw = (now: number) => {
      if (now - last >= 50 || last === 0) {
        last = now;
        const ratio = Math.min(2, window.devicePixelRatio || 1);
        const width = canvas.clientWidth, height = canvas.clientHeight;
        if (canvas.width !== Math.round(width * ratio)) { canvas.width = Math.round(width * ratio); canvas.height = Math.round(height * ratio); }
        ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
        ctx.clearRect(0, 0, width, height);
        ctx.fillStyle = getComputedStyle(canvas).color;
        ctx.globalAlpha = 0.26;
        const t = now / 1000;
        const cols = Math.ceil(width / cell), rows = Math.ceil(height / cell);
        for (let r = 0; r < rows; r++) {
          const ny = r / Math.max(rows, 1);
          for (let c = 0; c < cols; c++) {
            const nx = c / Math.max(cols, 1);
            const field = 0.5 + 0.25 * Math.sin(nx * 6 + t * 1.5) + 0.25 * Math.sin(ny * 5 - t * 1.1 + nx * 2);
            if (field * 0.72 > bayer(c, r)) ctx.fillRect(c * cell, r * cell, cell - 1.3, cell - 1.3);
          }
        }
      }
      if (!reduce) frame = requestAnimationFrame(draw);
    };
    frame = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(frame);
  }, []);
  return <canvas ref={ref} className="photo-dither" aria-hidden="true" />;
}

function PhotoThumb({ src, alt }: { src: string; alt: string }) {
  const imgRef = useRef<HTMLImageElement>(null);
  const [ready, setReady] = useState(false);
  useLayoutEffect(() => {
    if (imgRef.current?.complete && imgRef.current.naturalWidth > 0) setReady(true);
  }, [src]);
  return <>
    {!ready && <DitherSkeleton />}
    <img ref={imgRef} loading="lazy" decoding="async" src={src} alt={alt}
      className={ready ? 'photo-ready' : 'photo-loading'}
      onLoad={() => setReady(true)} onError={() => setReady(true)} />
  </>;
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

function Lightbox({ images, uid, setUid, close, localPreviews }: {
  images: Message[]; uid: string; setUid: (uid: string) => void; close: () => void;
  localPreviews: Map<string, string>;
}) {
  const [zoom, setZoom] = useState(1);
  const index = images.findIndex(item => item.uid === uid);
  const message = images[index];
  if (!message) return null;
  function move(offset: number) {
    const next = images[index + offset];
    if (next) { setZoom(1); setUid(next.uid); }
  }
  const fullSrc = localPreviews.get(message.uid) || media(message);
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
            <img src={fullSrc} alt={message.text || `Saved photo ${message.id}`}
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

function Edit({ message, close, save, remove, aiEnabled }: {
  message: Message; close: () => void; save: (item: Message) => void; remove: (uid: string) => void; aiEnabled: boolean;
}) {
  const [text, setText] = useState(message.text);
  const [category, setCategory] = useState(message.category);
  const [busy, setBusy] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [error, setError] = useState('');
  async function submit(event: FormEvent) {
    event.preventDefault();
    setBusy(true);
    setError('');
    try { save(await sendJson('messages/' + message.uid, { text, category }, 'PATCH') as Message); }
    catch (err) { setError((err as Error).message); setBusy(false); }
  }
  async function handleDelete() {
    setBusy(true);
    setError('');
    try {
      await api('messages/' + message.uid, { method: 'DELETE' });
      remove(message.uid);
    } catch (err) { setError((err as Error).message); setBusy(false); }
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
      <div className="edit-actions">
        {confirmDelete ? <>
          <button className="danger-button" type="button" disabled={busy} onClick={() => void handleDelete()}>
            {busy ? 'Deleting…' : 'Confirm delete'}
          </button>
          <button className="secondary" type="button" disabled={busy} onClick={() => setConfirmDelete(false)}>Cancel</button>
        </> : <button className="danger-ghost" type="button" disabled={busy} onClick={() => setConfirmDelete(true)}>Delete</button>}
        <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save changes'} <Check size={17} /></button>
      </div>
    </form>
  </Dialog>;
}

function GroupFooter({ group, editGroup, requestDelete }: {
  group: Message[]; editGroup: (items: Message[]) => void; requestDelete: (items: Message[]) => void;
}) {
  const first = group[0];
  const [open, setOpen] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    function onPointerDown(event: MouseEvent) {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) setOpen(false);
    }
    document.addEventListener('mousedown', onPointerDown);
    return () => document.removeEventListener('mousedown', onPointerDown);
  }, [open]);
  return <div className="message-meta">
    {first.category !== 'GN' && <span className="category-pill">{categories[first.category]}</span>}
    {group.length > 1 && <span className="album-count">{group.length} photos</span>}
    <time dateTime={first.created_at}>{timeLabel(first.created_at)}</time>
    <div className="msg-menu-wrap" ref={wrapRef}>
      <button type="button" className="icon-button edit-message" aria-label="Message options" aria-expanded={open}
        title="Message options" onClick={() => setOpen(value => !value)}>
        <Ellipsis size={15} />
      </button>
      {open && <div className="floating-menu msg-popover" role="menu">
        <button type="button" role="menuitem" onClick={() => { setOpen(false); editGroup(group); }}>
          <Pencil size={15} /> Edit
        </button>
        <button type="button" role="menuitem" className="danger-item" onClick={() => { setOpen(false); requestDelete(group); }}>
          <Trash2 size={15} /> Delete
        </button>
      </div>}
    </div>
  </div>;
}

function linkMeta(raw: string) {
  try {
    const parsed = new URL(raw);
    const host = parsed.hostname.replace(/^www\./, '').toLowerCase();
    const path = parsed.pathname.replace(/^\/+|\/+$/g, '');
    if (host.includes('instagram.com')) {
      const isReel = path.toLowerCase().startsWith('reel');
      return { title: isReel ? 'Instagram Reel' : 'Instagram', subtitle: host, host, tint: 'ig' };
    }
    if (host.includes('youtube.com') || host === 'youtu.be') {
      return { title: 'YouTube', subtitle: host, host, tint: 'yt' };
    }
    if (host.includes('pinterest.') || host === 'pin.it') {
      return { title: 'Pinterest', subtitle: host, host, tint: 'pin' };
    }
    if (host.includes('flipkart.') || host.includes('amazon.')) {
      return { title: host.includes('flipkart') ? 'Flipkart' : 'Amazon', subtitle: path || host, host, tint: 'shop' };
    }
    return { title: host, subtitle: path || host, host, tint: 'web' };
  } catch {
    return { title: 'Link', subtitle: raw, host: 'Link', tint: 'web' };
  }
}

function InstagramOutlineIcon({ size = 19 }: { size?: number }) {
  return <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
    <rect x="3" y="3" width="18" height="18" rx="5" ry="5" />
    <circle cx="12" cy="12" r="4" />
    <circle cx="17.5" cy="6.5" r="0.9" fill="currentColor" stroke="none" />
  </svg>;
}

function ExternalCard({ message }: { message: Message }) {
  const url = message.url ? safeUrl(message.url) : null;
  if (!url) return null;
  const meta = linkMeta(url);
  return <a className={`attachment-card sleek-link-card link-card-${meta.tint}`} href={url} target="_blank" rel="noreferrer">
    <span className={`attachment-icon link-tint-${meta.tint}`}>{meta.tint === 'ig' ? <InstagramOutlineIcon size={19} /> : <Link2 size={17} />}</span>
    <span className="attachment-label"><strong>{meta.title}</strong><span>{meta.subtitle}</span></span>
    <ArrowUpRight size={15} className="attachment-arrow" />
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

function Bubble({ group, active, editGroup, requestDelete, open, localPreviews }: {
  group: Message[]; active: string | null; editGroup: (items: Message[]) => void; requestDelete: (items: Message[]) => void;
  open: (uid: string) => void; localPreviews: Map<string, string>;
}) {
  const first = group[0];
  const isImage = first.kind === 'image';
  const sharedCaption = group.every(item => item.text === first.text);
  return <article className={`bubble ${isImage ? 'bubble-photo' : ''} ${group.length > 1 ? 'bubble-album' : ''} ${group.some(item => item.uid === active) ? 'highlight' : ''}`}>
    {isImage ? <>
      <div className={`photo-grid ${group.length > 1 ? 'album-grid' : ''}`}>
        {group.map(message => {
          const thumbSrc = localPreviews.get(message.uid) || media(message, '?thumb=1');
          return <div className={`photo-item ${message.uid === active ? 'photo-highlight' : ''}`} key={message.uid} id={'msg-' + message.uid}>
            <button type="button" className="photo-button" onClick={() => open(message.uid)} aria-label={`Open photo ${message.id}`}>
              <PhotoThumb src={thumbSrc} alt={message.text || `Saved photo ${message.id}`} />
            </button>
            {!sharedCaption && message.text && <p className="album-caption">{message.text}</p>}
          </div>;
        })}
      </div>
      {sharedCaption && first.text && <p className="message-text">{first.text}</p>}
      <GroupFooter group={group} editGroup={editGroup} requestDelete={requestDelete} />
    </> : <div id={'msg-' + first.uid}>
      {first.kind === 'link' && <ExternalCard message={first} />}
      {first.kind === 'pdf' && first.object_path && <PdfCard message={first} />}
      {first.text && <p className="message-text">{first.text}</p>}
      <GroupFooter group={group} editGroup={editGroup} requestDelete={requestDelete} />
    </div>}
  </article>;
}

function Result({ message, jump, localPreviews }: {
  message: Message; jump: (uid: string) => void; localPreviews: Map<string, string>;
}) {
  const Icon = message.kind === 'link' ? Link2 : message.kind === 'pdf' ? FileText : MessageSquare;
  const safe = message.kind === 'link' && message.url ? safeUrl(message.url) : null;
  const meta = safe ? linkMeta(safe) : null;
  const trimmed = message.text.trim();
  const title = trimmed || meta?.title || message.file_name || typeNames[message.kind];
  const parts: string[] = [];
  if (meta) parts.push(trimmed ? meta.host : meta.subtitle);
  if (message.category !== 'GN') parts.push(categories[message.category]);
  parts.push(dateLabel(message.created_at));
  return <button className={`result sleek-result ${meta ? `link-card-${meta.tint}` : ''}`} onClick={() => jump(message.uid)} title={`Jump to ${message.id} in chat`}>
    <span className={`result-icon ${meta ? `link-tint-${meta.tint}` : ''}`}>{message.kind === 'image' && message.object_path
      ? <img src={localPreviews.get(message.uid) || media(message, '?thumb=1')} alt="" decoding="async" />
      : meta?.tint === 'ig' ? <InstagramOutlineIcon size={19} /> : <Icon size={17} />}</span>
    <span className="result-content">
      <strong>{title}</strong>
      <span className="result-sub">{parts.join(' · ')}</span>
    </span>
    <ArrowUpRight size={15} className="result-arrow" />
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

function Composer({ append, aiEnabled, editingGroup, cancelEdit, onEdited, localPreviews }: {
  append: (messages: Message[], previewUrls?: string[]) => void;
  aiEnabled: boolean;
  editingGroup: Message[] | null;
  cancelEdit: () => void;
  onEdited: (removedIds: string[], updated: Message[], added: Message[], previewUrls?: string[]) => void;
  localPreviews: Map<string, string>;
}) {
  const [text, setText] = useState('');
  const [link, setLink] = useState('');
  const [showLink, setShowLink] = useState(false);
  const [showCategory, setShowCategory] = useState(false);
  const [plusOpen, setPlusOpen] = useState(false);
  const [selected, setSelected] = useState<Category | ''>('');
  const [existingItems, setExistingItems] = useState<Message[]>([]);
  const [photos, setPhotos] = useState<File[]>([]);
  const [busy, setBusy] = useState(false);
  const [progress, setProgress] = useState(0);
  const [showProgress, setShowProgress] = useState(false);
  const [error, setError] = useState('');
  const [drag, setDrag] = useState(false);
  const library = useRef<HTMLInputElement>(null);
  const camera = useRef<HTMLInputElement>(null);
  const body = useRef<HTMLTextAreaElement>(null);
  const linkInput = useRef<HTMLInputElement>(null);
  const plusWrap = useRef<HTMLDivElement>(null);
  const batch = useRef<string | null>(null);
  const sends = useRef(false);
  const isEditing = Boolean(editingGroup);
  const totalPhotos = existingItems.length + photos.length;
  const auto = suggestCategory(text + ' ' + link);
  const pasted = totalPhotos ? { url: null, note: text } : readLink(text.trim());
  const suggestionURL = link.trim() || pasted.url;
  const photoPreviews = useMemo(() => photos.map(file => URL.createObjectURL(file)), [photos]);
  const revokedExceptions = useRef<Set<string>>(new Set());
  useEffect(() => () => {
    photoPreviews.forEach(url => {
      if (!revokedExceptions.current.has(url)) URL.revokeObjectURL(url);
    });
  }, [photoPreviews]);

  useEffect(() => {
    if (!editingGroup) return;
    const first = editingGroup[0];
    if (!first) return;
    setText(first.text);
    setSelected(first.category);
    if (first.kind === 'image') {
      setExistingItems(editingGroup.filter(item => item.kind === 'image'));
      setLink('');
      setShowLink(false);
    } else {
      setExistingItems([]);
      if (first.url) { setLink(first.url); setShowLink(true); }
      else { setLink(''); setShowLink(false); }
    }
    setPhotos([]);
    setError('');
    batch.current = null;
    setTimeout(() => body.current?.focus(), 0);
  }, [editingGroup]);

  useEffect(() => {
    if (!plusOpen) return;
    function onPointerDown(event: MouseEvent) {
      if (plusWrap.current && !plusWrap.current.contains(event.target as Node)) setPlusOpen(false);
    }
    document.addEventListener('mousedown', onPointerDown);
    return () => document.removeEventListener('mousedown', onPointerDown);
  }, [plusOpen]);

  function resetBatch() { batch.current = null; setError(''); }
  function attach(files: FileList | File[]) {
    if (busy) return;
    resetBatch();
    if (showLink && link.trim()) {
      setError('Send or clear the link before attaching photos.');
      return;
    }
    const accepted = Array.from(files).filter(file => file.type.startsWith('image/') || /\.(jpe?g|png|webp|gif|avif|hei[cf])$/i.test(file.name));
    const available = 12 - totalPhotos;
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
  function clearComposer() {
    setExistingItems([]); setPhotos([]); setText(''); setLink(''); setShowLink(false); setSelected(''); setShowCategory(false);
    resetBatch();
  }

  const canSend = !busy && Boolean(text.trim() || link.trim() || totalPhotos);
  const hasTray = isEditing || totalPhotos > 0 || showLink || showCategory || showProgress || Boolean(error);

  async function submit(event?: FormEvent) {
    event?.preventDefault();
    if (sends.current || (!text.trim() && !link.trim() && !totalPhotos)) return;
    const entered = text.trim();
    const extracted = totalPhotos || link.trim() ? { url: null, note: entered } : readLink(entered);
    const url = link.trim() || extracted.url;
    const caption = extracted.url ? extracted.note : entered;
    const batchId = batch.current ?? crypto.randomUUID();
    batch.current = batchId;
    sends.current = true;
    setPlusOpen(false);
    setBusy(true);
    setError('');
    setProgress(8);
    setShowProgress(true);

    const startAt = performance.now();
    const expectedMs = photos.length ? Math.max(2400, photos.length * 2200) : 1600;
    const drift = window.setInterval(() => {
      const simulated = simulatedProgressCurve(expectedMs, performance.now() - startAt);
      setProgress(current => (simulated > current ? Math.min(97.5, simulated) : current));
    }, 65);

    try {
      const chosenCategory = selected || auto;
      if (editingGroup) {
        const keptIds = new Set(existingItems.map(item => item.uid));
        const removed = editingGroup.filter(item => !keptIds.has(item.uid));
        await Promise.all(removed.map(item => api('messages/' + item.uid, { method: 'DELETE' })));
        setProgress(current => Math.max(current, 28));
        const updated = await Promise.all(existingItems.map(item =>
          (item.text !== caption || item.category !== chosenCategory)
            ? sendJson('messages/' + item.uid, { text: caption, category: chosenCategory }, 'PATCH') as Promise<Message>
            : Promise.resolve(item)
        ));
        setProgress(current => Math.max(current, 45));
        let added: Message[] = [];
        const handedOffPreviews = [...photoPreviews];
        if (photos.length) {
          const fractions = new Array<number>(photos.length).fill(0);
          const updateFraction = (idx: number, val: number) => {
            fractions[idx] = Math.max(fractions[idx], val);
            const avg = fractions.reduce((sum, item) => sum + item, 0) / fractions.length;
            const live = 45 + avg * 42;
            setProgress(current => (live > current ? live : current));
          };
          let nextIndex = 0;
          const workerCount = Math.min(3, photos.length);
          await Promise.all(Array.from({ length: workerCount }, async () => {
            while (nextIndex < photos.length) {
              const current = nextIndex++;
              const prepared = await preparePhoto(photos[current]);
              updateFraction(current, 0.12);
              const form = new FormData();
              form.append('file', prepared);
              form.append('batch', batchId);
              form.append('index', String(current));
              await uploadWithProgress(form, ratio => updateFraction(current, 0.12 + ratio * 0.88));
            }
          }));
          added = await sendJson('messages', {
            batch: batchId, text: caption, category: chosenCategory, link: null,
            files: photos.map(file => file.name.slice(0, 255)),
            album: editingGroup[0]?.album ?? null,
          }) as Message[];
          handedOffPreviews.forEach(preview => revokedExceptions.current.add(preview));
        }
        window.clearInterval(drift);
        setProgress(100);
        clearComposer();
        onEdited(removed.map(item => item.uid), updated, added, photos.length ? handedOffPreviews : undefined);
        window.setTimeout(() => {
          if (!sends.current) { setShowProgress(false); setProgress(0); }
        }, 170);
        return;
      }

      if (photos.length) {
        const fractions = new Array<number>(photos.length).fill(0);
        const updateFraction = (idx: number, val: number) => {
          fractions[idx] = Math.max(fractions[idx], val);
          const avg = fractions.reduce((sum, item) => sum + item, 0) / fractions.length;
          const live = 8 + avg * 78;
          setProgress(current => (live > current ? live : current));
        };
        let nextIndex = 0;
        const workerCount = Math.min(3, photos.length);
        await Promise.all(Array.from({ length: workerCount }, async () => {
          while (nextIndex < photos.length) {
            const current = nextIndex++;
            const prepared = await preparePhoto(photos[current]);
            updateFraction(current, 0.12);
            const form = new FormData();
            form.append('file', prepared);
            form.append('batch', batchId);
            form.append('index', String(current));
            await uploadWithProgress(form, ratio => updateFraction(current, 0.12 + ratio * 0.88));
          }
        }));
      }
      setProgress(current => Math.max(current, 89));
      const items = await sendJson('messages', {
        batch: batchId, text: caption, category: chosenCategory, link: url,
        files: photos.map(file => file.name.slice(0, 255)),
      }) as Message[];
      window.clearInterval(drift);
      setProgress(100);
      const handedOffPreviews = [...photoPreviews];
      handedOffPreviews.forEach(preview => revokedExceptions.current.add(preview));
      clearComposer();
      append(items, handedOffPreviews);
      window.setTimeout(() => {
        if (!sends.current) {
          setShowProgress(false);
          setProgress(0);
        }
      }, 170);
    } catch (err) {
      window.clearInterval(drift);
      setShowProgress(false);
      setProgress(0);
      setError((err as Error).message);
    } finally {
      window.clearInterval(drift);
      setBusy(false);
      sends.current = false;
    }
  }

  return <form className={`composer ${drag ? 'dragging' : ''}`} onSubmit={submit}
    onDragOver={event => { if (event.dataTransfer.types.includes('Files')) { event.preventDefault(); setDrag(true); } }}
    onDragLeave={event => { if (!event.currentTarget.contains(event.relatedTarget as Node)) setDrag(false); }} onDrop={captureDrop}>
    <div className="composer-inner">
      <input type="file" aria-label="Choose photos" accept="image/*" multiple hidden ref={library}
        onChange={event => { if (event.target.files?.length) attach(event.target.files); event.target.value = ''; }} />
      <input type="file" aria-label="Take a photo" accept="image/*" capture="environment" hidden ref={camera}
        onChange={event => { if (event.target.files?.length) attach(event.target.files); event.target.value = ''; }} />

      {hasTray && <div className="composer-tray">
        {isEditing && <div className="editing-banner">
          <Pencil size={13} />
          <span>Editing message</span>
          <button type="button" className="icon-button" aria-label="Cancel editing" disabled={busy}
            onClick={() => { clearComposer(); cancelEdit(); }}>
            <X size={15} />
          </button>
        </div>}
        {totalPhotos > 0 && <div className="draft-photos" aria-label="Attached photos">
          {existingItems.map(item => <div key={item.uid}>
            <img src={localPreviews.get(item.uid) || media(item, '?thumb=1')} alt={item.id} />
            <button type="button" aria-label={`Remove ${item.id}`} disabled={busy} onClick={() => {
              resetBatch(); setExistingItems(previous => previous.filter(row => row.uid !== item.uid));
            }}><X size={12} strokeWidth={2.6} /></button>
          </div>)}
          {photos.map((photo, index) => <div key={photo.name + index}>
            <img src={photoPreviews[index]} alt={photo.name} />
            <button type="button" aria-label={`Remove photo ${index + 1}`} disabled={busy} onClick={() => {
              resetBatch(); setPhotos(previous => previous.filter((_, position) => index !== position));
            }}><X size={12} strokeWidth={2.6} /></button>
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
        {showProgress && <SendProgressBar progress={progress} active={busy} />}
        {error && <p className="error" role="alert">{error}</p>}
      </div>}

      <div className="composer-row">
        <div className="plus-menu-wrap" ref={plusWrap}>
          <button type="button" className={`plus-circle ${plusOpen || showLink || showCategory ? 'plus-active' : ''}`}
            aria-label="Add attachment or category" title="Add attachment or category" aria-expanded={plusOpen}
            disabled={busy} onClick={() => setPlusOpen(open => !open)}>
            <Plus size={20} strokeWidth={2.1} />
          </button>
          {plusOpen && <div className="floating-menu plus-popover" role="menu">
            <button type="button" role="menuitem" onClick={() => { setPlusOpen(false); library.current?.click(); }}>
              <ImageIcon size={16} /> Photo library
            </button>
            <button type="button" role="menuitem" className="camera-menu-item" onClick={() => { setPlusOpen(false); camera.current?.click(); }}>
              <Camera size={16} /> Take a photo
            </button>
            <button type="button" role="menuitem" onClick={() => {
              setPlusOpen(false);
              if (photos.length) { setError('Send or remove attached photos before adding a link.'); return; }
              setShowLink(true); setTimeout(() => linkInput.current?.focus(), 0);
            }}>
              <Link2 size={16} /> Attach a link
            </button>
            <button type="button" role="menuitem" onClick={() => { setPlusOpen(false); setShowCategory(value => !value); }}>
              <SlidersHorizontal size={16} /> {showCategory ? 'Hide category' : 'Choose category'}
            </button>
          </div>}
        </div>

        <div className="composer-bar">
          <button type="button" className="icon-button quick-photo-btn" aria-label="Attach photos" title="Attach photos"
            disabled={busy} onClick={() => library.current?.click()}>
            <ImageIcon size={19} />
          </button>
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
          <button type="submit" className={`send ${canSend ? 'send-ready' : ''}`}
            title={isEditing ? 'Save changes' : 'Send message'}
            aria-label={isEditing ? 'Save changes' : 'Send message'} disabled={!canSend}>
            {isEditing ? <Check size={17} strokeWidth={2.8} /> : <ArrowUp size={17} strokeWidth={2.8} />}
          </button>
        </div>
      </div>
    </div>
  </form>;
}

function Chat({ initialMessages, loadError, dark, themeMode, setThemeMode, aiEnabled }: {
  initialMessages: Message[]; loadError: boolean; dark: boolean;
  themeMode: 'system' | 'light' | 'dark'; setThemeMode: (mode: 'system' | 'light' | 'dark') => void; aiEnabled: boolean;
}) {
  const [messages, setMessages] = useState(initialMessages);
  const [query, setQuery] = useState('');
  const [kind, setKind] = useState<Kind | 'all'>('all');
  const [category, setCategory] = useState<Category | 'all'>('all');
  const [timeline, setTimeline] = useState(false);
  const [visible, setVisible] = useState(initialGroups);
  const [matchLimit, setMatchLimit] = useState(resultBatch);
  const [highlight, setHighlight] = useState<string | null>(null);
  const [editingGroup, setEditingGroup] = useState<Message[] | null>(null);
  const [confirmDeleteGroup, setConfirmDeleteGroup] = useState<Message[] | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [photo, setPhoto] = useState<string | null>(null);
  const [mobileNav, setMobileNav] = useState(false);
  const [moreMenu, setMoreMenu] = useState(false);
  const [notice, setNotice] = useState('');
  const [newest, setNewest] = useState(true);
  const [failed, setFailed] = useState(loadError);
  const [indexReady, setIndexReady] = useState(!loadError && initialMessages.length < initialMessageLimit);
  const [historyUnavailable, setHistoryUnavailable] = useState(false);
  const [localPreviews, setLocalPreviews] = useState<Map<string, string>>(() => new Map());
  const feed = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);
  const moreWrap = useRef<HTMLDivElement>(null);
  const historyEdge = useRef<HTMLDivElement>(null);
  const resultsEdge = useRef<HTMLDivElement>(null);
  const preloadedUrls = useRef<Set<string>>(new Set());
  const pendingJump = useRef<string | null>(null);
  const localChanges = useRef(0);
  const wantBottom = useRef(true);
  const previousHeight = useRef<number | null>(null);
  const prependAnchor = useRef<{ id: string; top: number } | null>(null);
  const firstIndexFetched = useRef(false);
  const refreshNowRef = useRef<(() => void) | null>(null);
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
  const hasFacet = kind !== 'all' || category !== 'all';
  const showResults = filtering && !timeline;
  const matches = useMemo(() => (filtering ? messages.filter(message =>
    (kind === 'all' || message.kind === kind) && (category === 'all' || message.category === category)
    && matchesQuery(message, query)).reverse() : []), [messages, filtering, kind, category, query]);

  const start = Math.max(0, groups.length - visible);
  const shown = groups.slice(start);

  useEffect(() => {
    const lookbackStart = Math.max(0, start - 24);
    const slice = groups.slice(lookbackStart, Math.min(groups.length, start + 14));
    for (let i = slice.length - 1; i >= 0; i--) {
      for (const item of slice[i]) {
        if (item.kind === 'image' && item.object_path && !localPreviews.has(item.uid)) {
          const url = media(item, '?thumb=1');
          if (!preloadedUrls.current.has(url)) {
            preloadedUrls.current.add(url);
            const img = new window.Image();
            img.decoding = 'async';
            img.src = url;
          }
        }
      }
    }
  }, [groups, start, localPreviews]);

  useEffect(() => {
    if (!moreMenu) return;
    function onPointerDown(event: MouseEvent) {
      if (moreWrap.current && !moreWrap.current.contains(event.target as Node)) setMoreMenu(false);
    }
    document.addEventListener('mousedown', onPointerDown);
    return () => document.removeEventListener('mousedown', onPointerDown);
  }, [moreMenu]);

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
    }, { root: pane, rootMargin: showResults ? '0px 0px 900px' : '2800px 0px 0px' });
    observer.observe(edge);
    return () => { expanded = true; observer.disconnect(); };
  }, [showResults, start, visible, matchLimit, matches.length]);

  useEffect(() => {
    function shortcuts(event: KeyboardEvent) {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k' && !document.querySelector('dialog[open]')) {
        event.preventDefault();
        search.current?.focus();
      }
      if (event.key === 'Escape') {
        setMobileNav(false);
        setMoreMenu(false);
      }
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
    refreshNowRef.current = () => { void refresh(); };
    const startup = setTimeout(refresh, 0);
    const interval = setInterval(refresh, 45000);
    document.addEventListener('visibilitychange', refresh);
    return () => {
      active = false;
      refreshNowRef.current = null;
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
    setVisible(Math.max(initialGroups, groups.length - position + 16));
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
  function append(items: Message[], previewUrls?: string[]) {
    localChanges.current++;
    if (previewUrls?.length) {
      setLocalPreviews(previous => {
        const next = new Map(previous);
        items.forEach((item, idx) => {
          if (previewUrls[idx]) next.set(item.uid, previewUrls[idx]);
        });
        return next;
      });
    }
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
      <div className="sidebar-brand">
        <div className="sidebar-brand-title"><HouseLogo size={24} /><h1>Your Own Filter</h1></div>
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
      <div className="chat-top-chrome">
        <header className="chat-header">
          <span className="header-logo house-logo" aria-hidden="true" title="Your Own Filter">
            <HouseLogo size={26} />
          </span>
          <div className="search-glass">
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
          </div>
          <div className="header-actions" ref={moreWrap}>
            <button type="button" className="header-action-btn filter-menu-btn" aria-label="Browse filters"
              title="Browse filters" aria-expanded={mobileNav} onClick={() => setMobileNav(open => !open)}>
              <ListFilter size={17} />
              {hasFacet && <span className="facet-dot" aria-hidden="true" />}
            </button>
            <span className="header-divider" aria-hidden="true" />
            <button type="button" className="header-action-btn" aria-label="Archive settings"
              title="Archive settings" aria-expanded={moreMenu} onClick={() => setMoreMenu(open => !open)}>
              <Ellipsis size={18} />
            </button>
            {moreMenu && <div className="floating-menu header-popover" role="menu">
              <div className="theme-segmented" role="radiogroup" aria-label="Appearance">
                {(['system', 'light', 'dark'] as const).map(mode => (
                  <button key={mode} type="button" role="radio" aria-checked={themeMode === mode}
                    className={themeMode === mode ? 'active' : ''}
                    onClick={() => setThemeMode(mode)}>
                    {mode === 'system' ? 'System' : mode === 'light' ? 'Light' : 'Dark'}
                  </button>
                ))}
              </div>
              <div className="menu-sep" aria-hidden="true" />
              <button type="button" role="menuitem" onClick={() => { setMoreMenu(false); refreshNowRef.current?.(); banner('Archive refreshed'); }}>
                <RefreshCw size={15} /> Refresh archive
              </button>
              <div className="menu-sep" aria-hidden="true" />
              <button type="button" role="menuitem" className="danger-item" onClick={() => { setMoreMenu(false); void logout(); }}>
                <LogOut size={15} /> Sign out
              </button>
            </div>}
          </div>
        </header>
        {filtering && <div className="filter-strip">
          {timeline ? <button onClick={() => { setTimeline(false); setHighlight(null); }}><ArrowLeft size={15} /> Back to matches</button>
            : <strong>{indexReady ? `${count(matches.length)} ${matches.length === 1 ? 'match' : 'matches'}` : historyUnavailable ? 'Results from recent messages' : 'Searching archive…'}</strong>}
          <div className="filter-chips">
            {query.trim() && <button type="button" className="filter-chip" onClick={() => {
              if (kind === 'all' && category === 'all') wantBottom.current = true;
              setQuery(''); setTimeline(false);
            }} aria-label={`Remove search filter ${query.trim()}`}>
              “{query.trim()}” <X size={12} />
            </button>}
            {kind !== 'all' && <button type="button" className="filter-chip" onClick={() => selectKind('all')} aria-label={`Remove type filter ${typeNames[kind]}`}>
              {typeNames[kind]} <X size={12} />
            </button>}
            {category !== 'all' && <button type="button" className="filter-chip" onClick={() => selectCategory('all')} aria-label={`Remove category filter ${categories[category]}`}>
              {categories[category]} <X size={12} />
            </button>}
          </div>
          <button className="clear-filters" onClick={reset}>Clear <X size={14} /></button>
        </div>}
      </div>

      <div className={`feed ${showResults ? 'feed-results' : ''} ${filtering ? 'feed-filtered' : ''}`} ref={feed} onScroll={event => {
        const pane = event.currentTarget;
        if (!showResults) setNewest(pane.scrollHeight - pane.scrollTop - pane.clientHeight < 160);
      }}>
        {failed && <div className="empty-state"><CircleHelp size={27} /><h2>The archive is unavailable</h2>
          <p>Try refreshing the page.</p><button className="secondary" onClick={() => window.location.reload()}>Refresh</button></div>}
        {!failed && (showResults ? <div className="result-list">
          {matches.length === 0 ? indexReady
            ? <div className="empty-state"><Search size={24} /><h2>No matches</h2><p>Try another search or clear a filter.</p></div>
            : <p className="history-status" role="status">{historyUnavailable ? 'Full archive unavailable. Retrying automatically.' : 'Looking through older messages…'}</p>
            : <>{matches.slice(0, matchLimit).map(item => <Result key={item.uid} message={item} jump={jump} localPreviews={localPreviews} />)}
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
              <Bubble group={group} active={highlight} editGroup={setEditingGroup} requestDelete={setConfirmDeleteGroup} open={setPhoto} localPreviews={localPreviews} />
            </div>;
          })}
        </div>)}
      </div>
      {!showResults && !newest && <button className="jump-latest" onClick={() => {
        feed.current?.scrollTo({ top: feed.current.scrollHeight, behavior: 'smooth' });
      }} aria-label="Jump to latest" title="Jump to latest"><ArrowDown size={17} /></button>}
      {notice && <div className="toast" role="status"><Check size={16} />{notice}</div>}
      <Composer append={append} aiEnabled={aiEnabled} editingGroup={editingGroup} cancelEdit={() => setEditingGroup(null)}
        localPreviews={localPreviews}
        onEdited={(removedIds, updated, added, previewUrls) => {
          localChanges.current++;
          if (added.length && previewUrls?.length) {
            setLocalPreviews(previous => {
              const next = new Map(previous);
              added.forEach((item, idx) => { if (previewUrls[idx]) next.set(item.uid, previewUrls[idx]); });
              return next;
            });
          }
          const removedSet = new Set(removedIds);
          const updatedMap = new Map(updated.map(item => [item.uid, item]));
          const addedSet = new Set(added.map(item => item.uid));
          setMessages(previous => sorted([
            ...previous.filter(item => !removedSet.has(item.uid) && !addedSet.has(item.uid)).map(item => updatedMap.get(item.uid) ?? item),
            ...added,
          ]));
          setEditingGroup(null);
          banner('Message updated');
        }} />
    </section>
    {photo && <Lightbox images={images} uid={photo} setUid={setPhoto} close={() => setPhoto(null)} localPreviews={localPreviews} />}
    {confirmDeleteGroup && <Dialog title="Delete message" className="edit-dialog" close={() => { if (!deleting) setConfirmDeleteGroup(null); }}>
      <form onSubmit={async event => {
        event.preventDefault();
        const targetGroup = confirmDeleteGroup;
        const removedSet = new Set(targetGroup.map(item => item.uid));
        const snapshot = messages;
        const previousEdit = editingGroup;
        // Optimistic UI: remove immediately, roll back if server delete fails.
        setDeleting(true);
        setConfirmDeleteGroup(null);
        localChanges.current++;
        setMessages(previous => previous.filter(row => !removedSet.has(row.uid)));
        if (editingGroup?.some(item => removedSet.has(item.uid))) setEditingGroup(null);
        banner(targetGroup.length > 1 ? `${targetGroup.length} photos deleted` : 'Message deleted');
        try {
          await Promise.all(targetGroup.map(item => api('messages/' + item.uid, { method: 'DELETE' })));
        } catch (err) {
          localChanges.current++;
          setMessages(snapshot);
          setEditingGroup(previousEdit);
          banner((err as Error).message || 'Delete failed — restored message');
        } finally {
          setDeleting(false);
        }
      }}>
        <header><div><p className="eyebrow">Confirm delete</p><h2>{confirmDeleteGroup.length > 1 ? `Delete ${confirmDeleteGroup.length} photos?` : 'Delete message?'}</h2></div>
          <button className="icon-button" type="button" aria-label="Cancel delete" onClick={() => setConfirmDeleteGroup(null)} disabled={deleting}><X size={19} /></button></header>
        <p className="field-help">This permanently removes the message from your database.</p>
        <div className="edit-actions">
          <button className="secondary" type="button" disabled={deleting} onClick={() => setConfirmDeleteGroup(null)}>Cancel</button>
          <button className="danger-button" type="submit" disabled={deleting} style={{ marginRight: 0 }}>
            {deleting ? 'Deleting…' : 'Delete'}
          </button>
        </div>
      </form>
    </Dialog>}
  </main>;
}

export default function Archive({ signedIn, initialMessages, loadError, aiEnabled }: {
  signedIn: boolean; initialMessages: Message[]; loadError: boolean; aiEnabled: boolean;
}) {
  const [themeMode, setThemeModeState] = useState<'system' | 'light' | 'dark'>('system');
  const [systemDark, setSystemDark] = useState(false);
  useEffect(() => {
    const saved = localStorage.getItem('archive-theme');
    if (saved === 'light' || saved === 'dark' || saved === 'system') setThemeModeState(saved);
    const mq = window.matchMedia('(prefers-color-scheme: dark)');
    setSystemDark(mq.matches);
    const listener = (event: MediaQueryListEvent) => setSystemDark(event.matches);
    mq.addEventListener('change', listener);
    return () => mq.removeEventListener('change', listener);
  }, []);
  const setThemeMode = (mode: 'system' | 'light' | 'dark') => {
    setThemeModeState(mode);
    localStorage.setItem('archive-theme', mode);
  };
  const dark = themeMode === 'system' ? systemDark : themeMode === 'dark';
  const toggle = () => setThemeMode(dark ? 'light' : 'dark');
  return <div className={`theme ${dark ? 'dark' : ''}`} data-theme={dark ? 'dark' : 'light'}>{signedIn
    ? <Chat initialMessages={initialMessages} loadError={loadError} aiEnabled={aiEnabled} dark={dark} themeMode={themeMode} setThemeMode={setThemeMode} />
    : <Login dark={dark} toggle={toggle} />}</div>;
}
