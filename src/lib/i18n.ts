// i18n loader for the Tech Explained pages.
// Content lives at src/data/i18n/<slug>/<locale>.json — one file per locale,
// so adding a language is a data change, not a code change.
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.join(process.cwd(), 'src', 'data', 'i18n');
const SITE = 'https://help.xinca.com';

export const SLUGS = ['what-is-lorawan', 'what-is-a-lorawan-sensor', 'what-is-a-lorawan-gateway', 'what-is-wifi-halow',
  'what-is-a-pressure-independent-valve', 'belimo-sensor-commissioning-nfc',
  'differential-pressure-transmitter-selection', 'motorised-zone-valve-how-it-works'];

export function locales(): Record<string, { label: string; lang: string; dir?: string; name: string }> {
  return JSON.parse(fs.readFileSync(path.join(ROOT, 'locales.json'), 'utf8'));
}

export function hasArticle(slug: string, locale: string): boolean {
  return fs.existsSync(path.join(ROOT, slug, `${locale}.json`));
}

export function loadArticle(slug: string, locale: string): any | null {
  const p = path.join(ROOT, slug, `${locale}.json`);
  if (!fs.existsSync(p)) return null;
  return JSON.parse(fs.readFileSync(p, 'utf8'));
}

export function availableLocales(slug: string): string[] {
  return Object.keys(locales()).filter((code) => hasArticle(slug, code));
}

export function urlFor(locale: string, slug: string): string {
  return locale === 'en' ? `${SITE}/a/${slug}/` : `${SITE}/${locale}/a/${slug}/`;
}

export function alternatesFor(slug: string) {
  return availableLocales(slug).map((code) => ({ code, href: urlFor(code, slug) }));
}

// Full hreflang cluster for the hub pages: `/` (en) plus every `/<locale>/` index.
// Every page in the cluster must list the same set, self included, to match the
// sitemap alternates and stay reciprocal.
export function hubAlternates() {
  return Object.keys(locales()).map((code) => ({
    code,
    href: code === 'en' ? `${SITE}/` : `${SITE}/${code}/`,
  }));
}

export function switcherFor(slug: string, current: string) {
  const all = locales();
  return availableLocales(slug)
    .filter((code) => code !== current)
    .map((code) => ({ code, href: urlFor(code, slug), label: all[code].label }));
}
