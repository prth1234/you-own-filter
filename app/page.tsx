import { cookies } from 'next/headers';
import Archive from '../components/archive';
import { initialMessageLimit } from '../lib/model';
import { cookieName, hasSession, listMessages } from '../lib/server';

export const dynamic = 'force-dynamic';

export default async function Page() {
  const token = (await cookies()).get(cookieName)?.value;
  const signedIn = hasSession(token);
  let initialMessages: Awaited<ReturnType<typeof listMessages>> = [];
  let loadError = false;
  if (signedIn) {
    try { initialMessages = await listMessages(initialMessageLimit); } catch { loadError = true; }
  }
  return <Archive signedIn={signedIn} initialMessages={initialMessages} loadError={loadError} aiEnabled={Boolean(process.env.OPENAI_API_KEY)} />;
}
