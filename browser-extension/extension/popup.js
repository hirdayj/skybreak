// Shows whether the Skybreak app is connected and whether it can use the current page.
const PAGE_NOTES = {
  ok: 'Skybreak can use this page.',
  sensitive_site: 'Not on banks and password sites.',
  restricted_page: 'The browser keeps extensions off this page.',
  incognito: 'Not in private windows.'
};

function show(state) {
  const words = state.connected ? ['Connected', 'Skybreak can work in this browser.']
    : state.hostMissing ? ["Skybreak isn't here", 'You need the Mac app.']
      : state.hostRunning ? ['Skybreak is closed', 'Open the app to connect.']
        : ['Not connected', 'It tries again by itself.'];
  document.getElementById('title').textContent = words[0];
  // Connected is said already. What matters then is this page.
  document.getElementById('detail').textContent = (state.connected && PAGE_NOTES[state.page]) || words[1];
  document.getElementById('get').hidden = state.connected || !state.hostMissing;
  document.getElementById('sky').className = state.connected ? 'on' : '';
}

chrome.runtime.sendMessage({ type: 'popupStatus' }).then(show, () => {
  show({ connected: false, hostRunning: false, hostMissing: false, page: 'unknown' });
});
