// Place search for the Add Pond dialog: forwards a typed place name to Google
// Places API (New) "Text Search", restricted to the Philippines, so the Google
// key stays on the server instead of shipping inside the web build or APK.
//
// Secret: GOOGLE_PLACES_KEY — a key allowed to call Places API (New) only,
// with no website/app restriction (requests come from this server, which
// sends neither a referrer nor an Android signature).
//
// Called by the app with the user's session (JWT verification on) and
// { query }. Replies with Google's { places: [...] } (name, address and
// position only), or { error } with Google's status (429 when over quota).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const GOOGLE_PLACES_KEY = Deno.env.get("GOOGLE_PLACES_KEY");

const MAX_QUERY_LENGTH = 200;

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...CORS_HEADERS },
  });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "Method not allowed." }, 405);

  const authHeader = req.headers.get("Authorization");
  if (!authHeader) return json({ error: "Missing Authorization header." }, 401);
  const userClient = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
    global: { headers: { Authorization: authHeader } },
  });
  const { data: userData, error: userError } = await userClient.auth.getUser();
  if (userError || !userData.user) return json({ error: "Invalid session." }, 401);

  if (!GOOGLE_PLACES_KEY) {
    console.error("places-search: GOOGLE_PLACES_KEY secret is not set");
    return json({ error: "Place search isn't configured." }, 500);
  }

  let query = "";
  try {
    const body = await req.json();
    if (typeof body?.query === "string") query = body.query.trim();
  } catch { /* not JSON */ }
  if (query.length < 2 || query.length > MAX_QUERY_LENGTH) {
    return json({ error: "Enter a place name to search for." }, 400);
  }

  try {
    const response = await fetch("https://places.googleapis.com/v1/places:searchText", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": GOOGLE_PLACES_KEY,
        // Only ask for what's shown: the name, address and position.
        "X-Goog-FieldMask": "places.displayName,places.formattedAddress,places.location",
      },
      body: JSON.stringify({
        textQuery: query,
        regionCode: "PH",
        languageCode: "en",
        pageSize: 8,
        // Bounding box around the Philippines.
        locationRestriction: {
          rectangle: {
            low: { latitude: 4.5, longitude: 116.9 },
            high: { latitude: 21.2, longitude: 126.7 },
          },
        },
      }),
    });
    const raw = await response.text();
    if (!response.ok) {
      console.error("places-search: Google Places", response.status, raw.slice(0, 500));
      return json({ error: "Google Places rejected the search." }, response.status === 429 ? 429 : 502);
    }
    let places: unknown = [];
    try {
      places = JSON.parse(raw)?.places ?? [];
    } catch { /* non-JSON */ }
    return json({ places });
  } catch (err) {
    console.error("places-search: request failed:", err);
    return json({ error: "Couldn't reach Google Places." }, 502);
  }
});
