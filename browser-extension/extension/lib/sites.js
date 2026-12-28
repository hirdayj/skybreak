// Which pages Skybreak may read and act on. Pure, so it runs in the service worker and in Node tests.

// Bank sign-ins and password manager vaults. The extension never reads or acts on these sites
// (subdomains included). Skybreak can send more hosts in `hello` (`sensitiveHosts`), which are added
// to this list, never removed from it.
export const SENSITIVE_HOSTS = Object.freeze([
  // Password managers
  '1password.com', '1password.ca', '1password.eu',
  'bitwarden.com', 'bitwarden.eu',
  'lastpass.com',
  'dashlane.com',
  'keepersecurity.com', 'keepersecurity.eu',
  'nordpass.com',
  'pass.proton.me',
  'roboform.com',
  'passwords.google.com',
  'vault.zoho.com',
  // Banks, cards and payments
  'chase.com', 'bankofamerica.com', 'wellsfargo.com', 'citi.com', 'citibank.com',
  'capitalone.com', 'usbank.com', 'pnc.com', 'schwab.com', 'fidelity.com', 'vanguard.com',
  'americanexpress.com', 'discover.com', 'ally.com', 'sofi.com', 'chime.com',
  'paypal.com', 'venmo.com', 'wise.com', 'revolut.com', 'monzo.com',
  'barclays.co.uk', 'hsbc.com', 'hsbc.co.uk', 'lloydsbank.com', 'natwest.com', 'santander.co.uk',
  'coinbase.com', 'kraken.com',
  // Banks whose name doesn't say so. For the others, see `namedLikeABank`.
  'n26.com', 'ing.nl', 'ing.de', 'ing.com', 'ing.es', 'ing.it', 'ing.be', 'ing.pl', 'bbva.es', 'bbva.com', 'bbva.mx', 'santander.com', 'santander.es',
  'santander.com.mx', 'santander.com.br', 'banamex.com', 'banorte.com', 'hsbc.com.mx', 'itau.com.br', 'bradesco.com.br', 'nubank.com.br',
  'bnpparibas.com', 'mabanque.bnpparibas', 'societegenerale.fr', 'credit-agricole.fr', 'creditmutuel.fr', 'boursorama.com', 'lcl.fr', 'cic.fr',
  'dkb.de', 'comdirect.de', 'consorsbank.de', 'traderepublic.com', 'intesasanpaolo.com', 'unicredit.it', 'unicredit.de', 'fineco.it',
  'abnamro.nl', 'bunq.com', 'asnbank.nl', 'kbc.be', 'belfius.be', 'ubs.com', 'postfinance.ch', 'nordea.com', 'nordea.se', 'nordea.dk', 'nordea.fi', 'seb.se',
  'handelsbanken.se', 'dnb.no', 'barclays.com', 'barclaycard.co.uk', 'halifax-online.co.uk', 'nationwide.co.uk', 'starlingbank.com', 'rbs.co.uk', 'tsb.co.uk',
  'rbc.com', 'rbcroyalbank.com', 'td.com', 'bmo.com', 'cibc.com', 'commbank.com.au', 'westpac.com.au', 'anz.com', 'nab.com.au',
  'truist.com', 'regions.com', 'key.com', 'navyfederal.org', 'usaa.com', 'robinhood.com', 'etrade.com', 'interactivebrokers.com',
  'morganstanley.com', 'binance.com', 'crypto.com', 'cash.app', 'klarna.com', 'skrill.com', 'payoneer.com'
]);

// Banks of the world can't be listed, but most have it in their name.
const BANK_NAME = /(^|-)bank(ing)?(-|$)|bank(ing)?$|^bankof|^banc(o|a)|banc(o|a)$|banque|sparkasse|raiffeisen|creditunion|bancaire/;
const NOT_A_BANK = /(food|power|data|blood|seed|eye|milk|time|image|clip|question|test|word|world|river|west|out|bur|song|piggy|gene|bio|job|idea|tool)-?bank$|^bancor$|^bancal/;

/** True when a part of the site's name says that it's a bank, or its address ends in ".bank", which only banks get. */
export function namedLikeABank(host) {
  return String(host || '').toLowerCase().split('.').some((part) => BANK_NAME.test(part) && !NOT_A_BANK.test(part));
}

// Pages the browser does not let extensions script.
const STORE_HOSTS = Object.freeze(['chromewebstore.google.com', 'microsoftedge.microsoft.com']);

/** Lowercase hostname without a trailing dot, or '' when the URL cannot be parsed. */
export function hostOf(rawURL) {
  try {
    return new URL(rawURL).hostname.toLowerCase().replace(/\.$/, '');
  } catch (_) {
    return '';
  }
}

/** True when `host` is `domain` or one of its subdomains. */
export function hostMatches(host, domain) {
  const h = String(host || '').toLowerCase();
  const d = String(domain || '').toLowerCase().replace(/^\*?\./, '');
  if (!h || !d) return false;
  return h === d || h.endsWith('.' + d);
}

/** Valid extra hosts sent by Skybreak: plain hostnames, lowercased, at most 500. */
export function cleanHostList(list) {
  if (!Array.isArray(list)) return [];
  const out = [];
  for (const raw of list.slice(0, 500)) {
    if (typeof raw !== 'string') continue;
    const h = raw.trim().toLowerCase().replace(/^\*?\./, '').replace(/\.$/, '');
    if (/^[a-z0-9.-]{1,253}$/.test(h) && h.includes('.')) out.push(h);
  }
  return out;
}

export function isSensitiveHost(host, extraHosts = []) {
  return namedLikeABank(host) || SENSITIVE_HOSTS.some((d) => hostMatches(host, d)) || extraHosts.some((d) => hostMatches(host, d));
}

/**
 * 'ok' when Skybreak may read and act on the page, else the error code to answer with:
 * 'restricted_page' (not a web page, or a page the browser keeps scripts out of) or
 * 'sensitive_site' (a bank or password manager).
 */
export function pagePolicy(rawURL, extraHosts = []) {
  let url;
  try {
    url = new URL(rawURL);
  } catch (_) {
    return 'restricted_page';
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return 'restricted_page';
  const host = url.hostname.toLowerCase().replace(/\.$/, '');
  if (STORE_HOSTS.some((d) => hostMatches(host, d))) return 'restricted_page';
  if (host === 'chrome.google.com' && url.pathname.startsWith('/webstore')) return 'restricted_page';
  if (isSensitiveHost(host, extraHosts)) return 'sensitive_site';
  return 'ok';
}

/**
 * True when a frame inside the page may be listed with it: anything but a bank or password manager site (a
 * payment form from one, say). A frame without a web address (about:blank, srcdoc) belongs to its page.
 */
export function subframeMayBeListed(rawURL, extraHosts = []) {
  const raw = String(rawURL || '');
  if (!/^https?:/i.test(raw)) return true;
  return pagePolicy(raw, extraHosts) !== 'sensitive_site';
}

const MONEY = /(^|[^a-z])(pay|pays|payment|payments|payframe|checkout|billing|card|cards|credit ?card|debit|wallet|bank|3ds2?|3d ?secure|acs|cvc|cvv|iban|secure ?(card|payment|pay))([^a-z]|$)/;

/** A frame where money may change hands. Its address, its name and what it is allowed to do say so. When unsure, it is one. */
export function isPaymentFrame(rawURL, words = '', extraHosts = []) {
  if (!subframeMayBeListed(rawURL, extraHosts)) return true;
  let address = '';
  try { const url = new URL(rawURL); address = `${url.hostname} ${url.pathname}`; } catch (_) { /* a frame its page wrote itself */ }
  // "securePayFrame" is three words.
  const line = `${address} ${words}`.replace(/([a-z])([A-Z])/g, '$1 $2').replace(/[_\-./]+/g, ' ').toLowerCase();
  return MONEY.test(line);
}

/** A test whether a person is there. That one is the owner's. */
export function isPersonCheck(rawURL, words = '') { return /captcha|challenge|turnstile|not a robot/i.test(`${rawURL} ${words}`); }
