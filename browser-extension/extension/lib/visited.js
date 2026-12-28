// Where the owner usually goes when they say a name: what the address bar would fill in. Pure, so Node tests can import it.
// Out of everything in the history only one address leaves this file, and never one of a bank, a login or a search.

import { pagePolicy } from './sites.js';

const DAY = 86400000;
export const VISITED_DAYS = 180;

const MAKERS = new Set(['google', 'microsoft', 'apple']);
const LOGIN_HOST = /^(login|signin|sso|auth|accounts?|id|idp|oauth|adfs)\d*\./;
const LOGIN_PATH = /(^|[/_.-])(log-?(in|out|off)|sign-?(in|out|up|off)|sso|saml2?|oauth2?|authorize|auth|callback|password|verify|register)([/_.-]|$)/i;
/** A part of the address that names one document, not the place where they all are. */
const isDocument = (part) => part.length >= 20 || /^\d{5,}$/.test(part);

const words = (text) => String(text || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().match(/[\p{L}\p{N}]+/gu) || [];

/** The searches that find it: as it was said, and as one word, because "chat gpt" is chatgpt.com. */
export function searchesFor(name) {
  const all = words(name).slice(0, 6);
  if (!all.length) return [];
  const out = new Set([all.join(' '), all.join('')]);
  if (all.length > 1 && MAKERS.has(all[0])) out.add(all.slice(1).join(' '));
  return [...out];
}

/** 2 when the site itself has that name, 1 when its pages say they belong to it, as "Inbox - Gmail" does, else 0. */
function fits(url, title, all) {
  const joined = all.join('');
  const labels = url.hostname.toLowerCase().split('.').slice(0, -1).map((label) => label.replace(/-/g, ''));
  if (labels.includes(joined) || (all.length > 1 && all.every((word) => labels.includes(word)))) return 2;
  const parts = String(title || '').split(/\s+[-–—|·•:]\s+/);
  return words(parts[parts.length - 1]).join('') === joined ? 1 : 0;
}

const weight = (days) => (days <= 4 ? 1 : days <= 14 ? 0.7 : days <= 31 ? 0.5 : days <= 90 ? 0.3 : 0.1);

/**
 * `items`: what chrome.history.search gave. Returns the address to open, or null when they don't go there often enough to tell.
 * The site they use most of those with the name, then the page of it they use most. Its front page wins when they use that too.
 */
export function usualPlace(name, items, now = Date.now(), extraHosts = []) {
  const said = words(name).slice(0, 6);
  if (!said.length || !Array.isArray(items)) return null;
  const names = said.length > 1 && MAKERS.has(said[0]) ? [said, said.slice(1)] : [said];
  for (const all of names) {
    const sites = new Map();
    const seen = new Set();
    // Whether a site may be named at all. Asked once for each, because a history has thousands of pages of a few sites.
    const allowed = new Map();
    const may = (url) => {
      if (!allowed.has(url.origin)) allowed.set(url.origin, pagePolicy(url.origin, extraHosts) === 'ok');
      return allowed.get(url.origin);
    };
    for (const item of items) {
      let url;
      try { url = new URL(item.url); } catch (_) { continue; }
      if (seen.has(item.url)) continue;
      seen.add(item.url);
      const fit = fits(url, item.title, all);
      if (!fit || !may(url) || url.username || url.password || LOGIN_HOST.test(url.hostname) || LOGIN_PATH.test(url.pathname)) continue;
      const typed = Math.max(0, item.typedCount || 0);
      const visits = Math.max(1, item.visitCount || 0);
      const score = (3 * Math.min(typed, 30) + Math.min(visits, 60)) * weight((now - (item.lastVisitTime || 0)) / DAY);
      const site = sites.get(url.host) || { origin: `${url.origin}/`, fit: 0, score: 0, typed: 0, visits: 0, pages: new Map() };
      sites.set(url.host, site);
      site.fit = Math.max(site.fit, fit);
      site.score += score;
      site.typed += typed;
      site.visits += visits;
      if (url.protocol === 'https:') site.origin = `${url.origin}/`;
      // What comes after "?" or "#" is one search or one message, and not where they go.
      if (url.search || url.pathname.split('/').some(isDocument)) continue;
      const address = `${url.origin}${url.pathname}`;
      const page = site.pages.get(address) || { address, score: 0, typed: 0, visits: 0 };
      page.score += score;
      page.typed += typed;
      page.visits += visits;
      site.pages.set(address, page);
    }
    // Once by accident is not a habit. A site that only says the name in its titles needs more.
    const usual = [...sites.values()].filter((site) => site.typed > 0 || site.visits >= (site.fit === 2 ? 3 : 6));
    const best = usual.sort((a, b) => b.fit - a.fit || b.score - a.score)[0];
    if (!best) continue;
    const pages = [...best.pages.values()].sort((a, b) => b.score - a.score);
    const front = pages.find((page) => page.address === best.origin);
    const top = pages[0];
    if (!top || top === front) return best.origin;
    // The front page is what the name stands for, unless they hardly ever stay there.
    if (front && front.score * 3 >= top.score && front.typed >= top.typed) return best.origin;
    return top.typed > 0 || (top.visits >= 4 && top.score * 10 >= best.score) ? top.address : best.origin;
  }
  return null;
}
