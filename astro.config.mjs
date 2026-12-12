// @ts-check
import { defineConfig } from 'astro/config';
import tailwind from '@astrojs/tailwind';
import sitemap from '@astrojs/sitemap';

// https://astro.build/config
export default defineConfig({
  site: 'https://help.xinca.com',
  output: 'static',
  trailingSlash: 'always',
  build: {
    assets: 'assets'
  },
  integrations: [
    tailwind(),
    sitemap({
      // Locale-aware sitemap: emits xhtml:link alternates for the unprefixed
      // EN default. `locales` is a Record<code, hreflang>, not an array.
      i18n: {
        defaultLocale: 'en',
        locales: {
          ar: 'ar', de: 'de', en: 'en', es: 'es', fi: 'fi', fr: 'fr', he: 'he',
          hi: 'hi', id: 'id', it: 'it', ja: 'ja', ko: 'ko', ms: 'ms', nl: 'nl',
          pl: 'pl', 'pt-BR': 'pt-BR', ro: 'ro', sv: 'sv', th: 'th', vi: 'vi',
          'zh-TW': 'zh-TW',
        },
      },
      // /admin is a pipeline dashboard; /qa and /faq are redirect stubs; the
      // five /kb/ slugs below are shadowed by other canonical pages — keep all
      // of them out of the public sitemap
      filter: (page) =>
        !page.includes('/admin') &&
        !page.includes('/qa/') &&
        !page.includes('/faq/') &&
        ![
          'ai-building-energy-management',
          'data-center-energy-efficiency',
          'data-center-glycol-cooling',
          'energy-efficiency-building-codes-asia',
          'iaq-monitoring-commercial-buildings',
        ].some((slug) => page.includes(`/kb/${slug}/`)),
    }),
  ],
});
