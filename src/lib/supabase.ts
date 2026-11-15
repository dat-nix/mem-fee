import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';

function config(useServiceKey = false) {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = useServiceKey
    ? process.env.SUPABASE_SERVICE_KEY ?? process.env.SUPABASE_SERVICE_ROLE_KEY
    : process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !key) throw new Error('Supabase environment is incomplete');
  return { url, key };
}

export async function createClient() {
  const { url, key } = config();
  const cookieStore = await cookies();
  return createServerClient(url, key, {
    cookies: {
      getAll: () => cookieStore.getAll(),
      setAll(cookiesToSet) {
        try {
          for (const { name, value, options } of cookiesToSet) {
            cookieStore.set(name, value, options);
          }
        } catch {
          // Server components cannot persist refreshed cookies; proxy does it.
        }
      },
    },
  });
}

export async function createAdminClient() {
  const { url, key } = config(true);
  return createServerClient(url, key, {
    cookies: {
      getAll: () => [],
      setAll: () => {},
    },
  });
}
