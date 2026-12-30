



const filter = document.getElementById('filter');
const empty = document.getElementById('empty');
const items = Array.from(document.querySelectorAll('.card, .row'));
const sections = Array.from(document.querySelectorAll('section'));
const controls = Array.from(document.querySelectorAll('[data-key]'));
function applyTheme(value) {
  const theme = Number(value);
  const prefersLight = window.matchMedia('(prefers-color-scheme: light)').matches;
  document.documentElement.dataset.theme = theme === 1 ? 'light' : theme === 2 ? 'dark' : prefersLight ? 'light' : 'dark';
}

function sendMessage(name, args) {
  if (window.chrome && typeof window.chrome.send === 'function') {
    window.chrome.send(name, args || []);
    return true;
  }
  return false;
}

window.whisterSettings = {
  onAbout(info) {
    for (const el of document.querySelectorAll('[data-about]')) {
      el.textContent = info[el.dataset.about] ?? '';
    }
  },

  onSearchEngines(engines) {
    for (const select of document.querySelectorAll('select.engine')) {
      select.replaceChildren();
      for (const engine of engines) {
        const option = document.createElement('option');
        option.value = engine.id;
        option.textContent = engine.name;
        option.selected = engine.selected;
        select.appendChild(option);
      }
    }
    renderEngineTiles(engines);
  },

  onSettings(values) {
    for (const el of controls) {
      const value = values[el.dataset.key];
      if (value === undefined) {
        continue;
      }
      if (el.type === 'checkbox') {
        el.checked = value;
      } else {
        el.value = value;
      }
    }
    applyTheme(values['browser.theme.color_scheme2']);
  },
  onUpdateCheckResult(status, version, installerUrl, sha256, size) {
    const button = document.getElementById('check-updates-btn');
    const statusText = document.getElementById('update-status-text');
    const downloadRow = document.getElementById('update-download-row');
    const downloadButton = document.getElementById('download-verify-btn');
    const installRow = document.getElementById('update-install-row');
    const latestLink = document.getElementById('latest-build-link');
    if (!button || !statusText || !downloadRow || !downloadButton ||
        !installRow || !latestLink) return;

    button.classList.remove('loading');
    button.disabled = false;
    switch (status) {
      case 'up_to_date':
        statusText.textContent = `Whister is up to date (version ${version}).`;
        latestLink.href = 'https://beta-updates.whisterbrowser.com/';
        latestLink.textContent = 'Get latest build';
        downloadRow.hidden = true;
        installRow.hidden = true;
        break;
      case 'update_available':
        statusText.textContent = `Whister ${version} is available. Download and verify it before installing.`;
        latestLink.href = installerUrl;
        latestLink.textContent = `Download ${version}`;
        downloadRow.hidden = false;
        installRow.hidden = true;
        downloadButton.disabled = false;
        downloadButton.dataset.expectedHash = sha256;
        downloadButton.dataset.expectedSize = String(size);
        break;
      case 'error':
      default:
        statusText.textContent = 'Could not validate the beta update manifest. Try again later.';
        latestLink.href = 'https://beta-updates.whisterbrowser.com/';
        latestLink.textContent = 'Get latest build';
        downloadRow.hidden = true;
        installRow.hidden = true;
        break;
    }
  },

  onInstalledBrowsers(browsers) {
    renderDetectedBrowsers(Array.isArray(browsers) ? browsers : []);
  },

  onBrowserImport(result) {
    const status = document.getElementById('browser-import-status');
    if (!status || !result) return;
    status.textContent = result.message || (result.ok ? 'Import finished.' : 'Import failed.');
  },

  onUBlockFilterListUpdate(result) {
    const statusText = document.getElementById('ublock-filter-status');
    const button = document.getElementById('ublock-filter-update');
    if (!statusText || !button || !result) return;

    const status = result.status || 'error';
    if (status === 'unavailable') {
      window.whisterFilterRetries = (window.whisterFilterRetries || 0) + 1;
      if (window.whisterFilterRetries <= 8) {
        statusText.dataset.state = 'running';
        statusText.textContent = result.message || 'uBlock Origin is still starting…';
        button.disabled = true;
        window.clearTimeout(window.whisterFilterPoll);
        window.whisterFilterPoll = window.setTimeout(() => {
          sendMessage('startUBlockFilterListUpdate');
        }, 500);
        return;
      }
    } else {
      window.whisterFilterRetries = 0;
    }
    statusText.dataset.state = status === 'unavailable' ? 'error' : status;
    statusText.textContent = result.message || 'Could not update filter lists. You can continue.';
    button.disabled = status === 'running';
    if (status === 'running') {
      window.clearTimeout(window.whisterFilterPoll);
      window.whisterFilterPoll = window.setTimeout(() => {
        sendMessage('getUBlockFilterListUpdateStatus');
      }, 600);
      if (!window.whisterFilterTimeoutArmed) {
        window.whisterFilterTimeoutArmed = true;
        window.whisterFilterTimeout = window.setTimeout(() => {
          if (statusText.dataset.state === 'running') {
            statusText.dataset.state = 'error';
            statusText.textContent = 'The filter list download is taking too long. You can continue, and uBlock Origin will retry later.';
            button.disabled = false;
          }
        }, 180000);
      }
      return;
    }
    window.clearTimeout(window.whisterFilterPoll);
    window.clearTimeout(window.whisterFilterTimeout);
    window.whisterFilterTimeoutArmed = false;
  },

  onUpdateDownloadResult(status, version, hash) {
    const statusText = document.getElementById('update-status-text');
    const downloadButton = document.getElementById('download-verify-btn');
    const checkButton = document.getElementById('check-updates-btn');
    const downloadRow = document.getElementById('update-download-row');
    const installRow = document.getElementById('update-install-row');
    const hashText = document.getElementById('update-sha256');
    if (!statusText || !downloadButton || !checkButton || !downloadRow || !installRow ||
        !hashText) return;

    downloadButton.disabled = status === 'downloading';
    checkButton.disabled = status === 'downloading';
    switch (status) {
      case 'downloading':
        statusText.textContent = 'Downloading the installer for SHA-256 verification…';
        break;
      case 'verified':
        statusText.textContent = `Whister ${version} downloaded and SHA-256 verified.`;
        hashText.textContent = hash;
        downloadRow.hidden = true;
        installRow.hidden = false;
        break;
      case 'checksum_mismatch':
        statusText.textContent = `SHA-256 verification failed. The downloaded file was deleted. Expected: ${hash}`;
        installRow.hidden = true;
        break;
      case 'installer_started':
        statusText.textContent = `The verified ${version} installer was opened. Follow its prompts to update.`;
        installRow.hidden = true;
        break;
      case 'error':
      default:
        statusText.textContent = 'The installer could not be downloaded or verified. No update was installed.';
        downloadButton.disabled = false;
        break;
    }
  }
};

for (const el of controls) {
  el.addEventListener('change', () => {
    let value;
    if (el.type === 'checkbox') {
      value = el.checked;
    } else if (el.dataset.type === 'int') {
      value = Number(el.value);
    } else {
      value = el.value.trim();
    }
    sendMessage('setSetting', [el.dataset.key, value]);
  });
}

sendMessage('getSettings');
sendMessage('getAboutInfo');
sendMessage('getSearchEngines');
if (document.getElementById('browser-detect')) {
  if (!sendMessage('detectInstalledBrowsers')) {
    renderDetectedBrowsers(null);
  }
}
if (document.getElementById('engine-tiles') && !(window.chrome && typeof window.chrome.send === 'function')) {
  renderEngineTiles([
    { id: 1, name: 'Google', selected: true },
    { id: 2, name: 'Bing', selected: false },
    { id: 3, name: 'DuckDuckGo', selected: false },
    { id: 4, name: 'Brave', selected: false }
  ]);
}

for (const select of document.querySelectorAll('select.engine')) {
  select.addEventListener('change', () => {
    sendMessage('setSearchEngine', [Number(select.value)]);
  });
}

for (const link of document.querySelectorAll('a[data-webui-navigate]')) {
  link.addEventListener('click', (event) => {
    event.preventDefault();
    sendMessage('navigateToUrl', [link.href]);
  });
}

const updateButton = document.getElementById('check-updates-btn');
if (updateButton) {
  updateButton.addEventListener('click', () => {
    updateButton.classList.add('loading');
    updateButton.disabled = true;
    document.getElementById('update-download-row').hidden = true;
    document.getElementById('update-install-row').hidden = true;
    sendMessage('checkWhisterUpdates');
  });
}

const verifyUpdateButton = document.getElementById('download-verify-btn');
if (verifyUpdateButton) {
  verifyUpdateButton.addEventListener('click', () => {
    verifyUpdateButton.disabled = true;
    document.getElementById('check-updates-btn').disabled = true;
    sendMessage('downloadAndVerifyWhisterUpdate');
  });
}

const installUpdateButton = document.getElementById('install-verified-btn');
if (installUpdateButton) {
  installUpdateButton.addEventListener('click', () => {
    sendMessage('installVerifiedWhisterUpdate');
  });
}

const steps = Array.from(document.querySelectorAll('.step'));
let currentStep = 0;

function renderDetectedBrowsers(browsers) {
  const root = document.getElementById('browser-detect');
  if (!root) return;
  root.replaceChildren();
  const status = document.createElement('p');
  status.id = 'browser-import-status';
  status.className = 'setup-aside';
  if (!browsers) {
    status.textContent = 'Browser detection runs in Whister. You can still import bookmarks from an HTML file.';
    root.appendChild(status);
    return;
  }
  if (!browsers.length) {
    status.textContent = 'No supported browsers were found. You can import bookmarks from an HTML file.';
    root.appendChild(status);
    return;
  }
  for (const browser of browsers) {
    const row = document.createElement('div');
    row.className = 'browser-row';
    const text = document.createElement('span');
    const name = document.createElement('b');
    name.textContent = browser.name;
    const detail = document.createElement('small');
    detail.textContent = browser.importKind === 'importer'
      ? 'Opens Import for bookmarks, history, and passwords.'
      : 'Imports bookmarks only. Passwords stay in the other browser.';
    text.append(name, detail);
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'secondary-link';
    if (browser.importKind === 'importer') {
      button.textContent = 'Open Import';
      button.addEventListener('click', () => {
        window.open('whister://settings/importData', '_blank');
      });
    } else {
      button.textContent = 'Import bookmarks';
      button.addEventListener('click', () => {
        status.textContent = 'Importing bookmarks from ' + browser.name + '…';
        button.disabled = true;
        if (!sendMessage('importBrowserBookmarks', [browser.id])) {
          status.textContent = 'Bookmark import is available in Whister.';
          button.disabled = false;
        }
      });
    }
    row.append(text, button);
    root.appendChild(row);
  }
  root.appendChild(status);
}

function renderEngineTiles(engines) {
  const root = document.getElementById('engine-tiles');
  if (!root) return;
  root.replaceChildren();
  for (const engine of engines) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'engine-tile';
    button.dataset.id = String(engine.id);
    button.setAttribute('aria-pressed', engine.selected ? 'true' : 'false');
    const mark = document.createElement('span');
    mark.className = 'engine-mark';
    mark.setAttribute('aria-hidden', 'true');
    mark.textContent = (engine.name || '?').trim().charAt(0).toUpperCase();
    const label = document.createElement('span');
    label.textContent = engine.name;
    button.append(mark, label);
    button.addEventListener('click', () => {
      sendMessage('setSearchEngine', [Number(engine.id)]);
      for (const tile of root.querySelectorAll('.engine-tile')) {
        tile.setAttribute('aria-pressed', tile === button ? 'true' : 'false');
      }
      const select = document.querySelector('select.engine');
      if (select) select.value = String(engine.id);
    });
    root.appendChild(button);
  }
}

function showStep(index) {
  currentStep = Math.max(0, Math.min(steps.length - 1, index));
  document.body.dataset.step = String(currentStep);
  steps.forEach((step, stepIndex) => {
    step.hidden = stepIndex !== currentStep;
  });
  document.querySelectorAll('.dots span').forEach((dot, dotIndex) => {
    dot.classList.toggle('on', dotIndex <= currentStep);
    dot.classList.toggle('active', dotIndex === currentStep);
  });
  const heading = steps[currentStep].querySelector('h1');
  if (heading) heading.focus({ preventScroll: true });
  const progress = document.querySelector('.dots');
  if (progress) {
    progress.setAttribute('aria-valuenow', String(currentStep + 1));
    progress.setAttribute('aria-valuetext', `Step ${currentStep + 1} of ${steps.length}`);
  }
  const count = document.getElementById('setup-count');
  if (count) {
    count.textContent = `${currentStep + 1} of ${steps.length}`;
  }
}

if (steps.length) {
  const progress = document.querySelector('.dots');
  if (progress) {
    progress.setAttribute('role', 'progressbar');
    progress.setAttribute('aria-valuemin', '1');
    progress.setAttribute('aria-valuemax', String(steps.length));
  }
  for (const button of document.querySelectorAll('[data-next]')) {
    button.addEventListener('click', () => showStep(currentStep + 1));
  }
  for (const button of document.querySelectorAll('[data-back]')) {
    button.addEventListener('click', () => showStep(currentStep - 1));
  }

  const intro = document.getElementById('setup-intro');
  const setupMain = document.querySelector('.setup main');
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  let introDone = false;
  function finishIntro() {
    if (introDone) return;
    introDone = true;
    if (intro) intro.remove();
    document.body.classList.remove('setup-intro-active');
    if (setupMain) setupMain.removeAttribute('aria-hidden');
    showStep(0);
  }
  if (!intro || reduceMotion) {
    finishIntro();
  } else {
    const skip = document.getElementById('setup-intro-skip');
    if (skip) skip.focus({ preventScroll: true });
    const leave = () => {
      if (introDone || intro.classList.contains('is-leaving')) return;
      intro.classList.add('is-leaving');
      document.body.classList.remove('setup-intro-active');
      window.setTimeout(finishIntro, 420);
    };
    if (skip) skip.addEventListener('click', leave);
    intro.addEventListener('click', (event) => {
      if (event.target === intro) leave();
    });
    document.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') leave();
    });
    window.setTimeout(leave, 2100);
  }
}

const filterUpdateButton = document.getElementById('ublock-filter-update');
if (filterUpdateButton) {
  filterUpdateButton.addEventListener('click', () => {
    const statusText = document.getElementById('ublock-filter-status');
    filterUpdateButton.disabled = true;
    window.whisterFilterRetries = 0;
    window.whisterFilterTimeoutArmed = false;
    window.clearTimeout(window.whisterFilterTimeout);
    if (statusText) {
      statusText.dataset.state = 'running';
      statusText.textContent = 'Downloading the latest uBlock Origin filter lists…';
    }
    if (!sendMessage('startUBlockFilterListUpdate')) {
      if (statusText) {
        statusText.dataset.state = 'error';
        statusText.textContent = 'Filter list updates are available in Whister setup. You can continue.';
      }
      filterUpdateButton.disabled = false;
    }
  });
}

const finishButton = document.getElementById('finish');
if (finishButton) {
  finishButton.addEventListener('click', () => {
    window.location.href = 'whister://newtab';
  });
}

const navLinks = Array.from(document.querySelectorAll('.side a'));
function route() {
  if (!sections.length || !navLinks.length) {
    return;
  }
  const wanted = location.hash.slice(1);
  const name = sections.some((section) => section.id === wanted) ? wanted : sections[0].id;
  for (const section of sections) {
    section.hidden = section.id !== name;
  }
  for (const link of navLinks) {
    link.classList.toggle('active', link.getAttribute('href') === '#' + name);
  }
  empty.hidden = true;
}
window.addEventListener('hashchange', route);
route();

if (filter) {
  filter.addEventListener('input', () => {
    const query = filter.value.trim().toLowerCase();
    if (query === '') {
      for (const item of items) item.hidden = false;
      route();
      return;
    }
    for (const item of items) {
      item.hidden = !item.textContent.toLowerCase().includes(query);
    }
    let anyVisible = false;
    for (const section of sections) {
      const visible = section.querySelector('.card:not([hidden]), .row:not([hidden])') !== null;
      section.hidden = !visible;
      anyVisible = anyVisible || visible;
    }
    empty.hidden = anyVisible;
  });
}
