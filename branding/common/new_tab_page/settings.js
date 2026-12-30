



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

  onBangsDownload(result) {
    const statusText = document.getElementById('bangs-status');
    const button = document.getElementById('bangs-download');
    if (!statusText || !button || !result) return;
    const status = result.status || 'error';
    statusText.dataset.state = status;
    statusText.textContent = result.message || 'Could not update bangs. You can continue.';
    button.disabled = status === 'running';
    if (Number.isFinite(result.count)) {
      window.whisterBangCount = result.count;
      if (status === 'success' && document.body.dataset.step === '5') {
        animateBangCount(result.count, false);
      } else if (document.body.dataset.step === '5') {
        animateBangCount(result.count, true);
      }
    }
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

const importHelp = {
  chrome: 'In Chrome, open chrome://password-manager/settings, then Export passwords and Download file.',
  'chrome-beta': 'In Chrome Beta, open chrome://password-manager/settings, then Export passwords and Download file.',
  edge: 'In Edge, open Passwords, use the more menu, and choose Export passwords. Bookmarks can come in through Open Import.',
  brave: 'In Brave, open brave://password-manager/settings, then Export passwords and Download file.',
  helium: 'Helium uses the Chromium password page. Open its password manager settings and export a CSV.',
  vivaldi: 'In Vivaldi, open vivaldi://password-manager/settings and export passwords.',
  opera: 'In Opera, open Settings, Privacy & security, Passwords, then Export passwords.',
  'opera-gx': 'In Opera GX, open Settings, Privacy & security, Passwords, then Export passwords.',
  firefox: 'Firefox passwords can come in through Open Import. You can also export them from about:logins if you prefer a CSV.'
};

function svgNode(name, attrs) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', name);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  return node;
}

function browserMarkNode(id) {
  const group = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  if (id === 'firefox') {
    group.append(
      svgNode('circle', { cx: '36', cy: '36', r: '16', fill: '#fff7ed' }),
      svgNode('path', { d: 'M24 34c4-10 20-12 26-4-6 2-8 8-6 14-8 4-18 2-20-10z', fill: '#ea580c' })
    );
    return group;
  }
  if (id === 'edge') {
    group.append(svgNode('path', { d: 'M22 40c8 10 28 8 30-6-8 4-16 2-20-6 8-2 16 2 20 8 2-12-10-22-24-16-6 4-8 12-6 20z', fill: '#fff' }));
    return group;
  }
  if (id === 'brave') {
    group.append(
      svgNode('path', { d: 'M36 18l16 9-4 20-12 8-12-8-4-20z', fill: '#fff' }),
      svgNode('path', { d: 'M36 26l8 5-2 10-6 4-6-4-2-10z', fill: '#6d28d9' })
    );
    return group;
  }
  if (id === 'opera' || id === 'opera-gx') {
    group.append(svgNode('ellipse', { cx: '36', cy: '36', rx: '12', ry: '16', fill: 'none', stroke: '#fff', 'stroke-width': '5' }));
    return group;
  }
  if (id === 'vivaldi') {
    group.append(svgNode('path', { d: 'M22 24h10l4 16 4-16h10L40 50H32z', fill: '#fff' }));
    return group;
  }
  if (id === 'helium') {
    group.append(
      svgNode('circle', { cx: '36', cy: '36', r: '14', fill: '#e0f2fe' }),
      svgNode('circle', { cx: '36', cy: '36', r: '6', fill: '#0369a1' })
    );
    return group;
  }
  group.append(
    svgNode('circle', { cx: '36', cy: '36', r: '16', fill: '#fff' }),
    svgNode('circle', { cx: '36', cy: '36', r: '8', fill: '#1d4ed8' }),
    svgNode('path', { d: 'M36 20a16 16 0 0 1 14 8H36z', fill: '#ef4444' }),
    svgNode('path', { d: 'M50 28a16 16 0 0 1-6 22l-8-14z', fill: '#facc15' }),
    svgNode('path', { d: 'M44 50a16 16 0 0 1-22-8l14-6z', fill: '#22c55e' })
  );
  return group;
}

function renderImportScene(browsers) {
  const sources = document.getElementById('import-sources');
  const flows = document.getElementById('import-flows');
  if (!sources || !flows) return;
  sources.replaceChildren();
  flows.replaceChildren();
  const shown = (browsers || []).slice(0, 3);
  const colors = {
    chrome: ['#60a5fa', '#1d4ed8'],
    'chrome-beta': ['#93c5fd', '#1e40af'],
    firefox: ['#fb923c', '#c2410c'],
    brave: ['#c4b5fd', '#6d28d9'],
    edge: ['#67e8f9', '#0e7490'],
    helium: ['#7dd3fc', '#0369a1'],
    vivaldi: ['#fda4af', '#be123c'],
    opera: ['#fb7185', '#9f1239'],
    'opera-gx': ['#c084fc', '#6b21a8']
  };
  shown.forEach((browser, index) => {
    const y = shown.length === 1 ? 122 : 28 + index * 94;
    const pair = colors[browser.id] || ['#94a3b8', '#334155'];
    const ns = 'http://www.w3.org/2000/svg';
    const group = document.createElementNS(ns, 'g');
    group.setAttribute('class', 'flow-browser');
    const defs = document.createElementNS(ns, 'defs');
    const gradient = document.createElementNS(ns, 'linearGradient');
    gradient.setAttribute('id', 'mark-' + index);
    gradient.setAttribute('x1', '0');
    gradient.setAttribute('y1', '0');
    gradient.setAttribute('x2', '1');
    gradient.setAttribute('y2', '1');
    const stopA = document.createElementNS(ns, 'stop');
    stopA.setAttribute('offset', '0');
    stopA.setAttribute('stop-color', pair[0]);
    const stopB = document.createElementNS(ns, 'stop');
    stopB.setAttribute('offset', '1');
    stopB.setAttribute('stop-color', pair[1]);
    gradient.append(stopA, stopB);
    defs.appendChild(gradient);
    const tile = document.createElementNS(ns, 'rect');
    tile.setAttribute('x', '24');
    tile.setAttribute('y', String(y));
    tile.setAttribute('width', '118');
    tile.setAttribute('height', '78');
    tile.setAttribute('rx', '20');
    tile.setAttribute('fill', 'url(#mark-' + index + ')');
    const mark = document.createElementNS(ns, 'g');
    mark.setAttribute('transform', 'translate(24 ' + y + ')');
    mark.appendChild(browserMarkNode(browser.id));
    group.append(defs, tile, mark);
    sources.appendChild(group);
    const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    const startY = y + 39;
    path.setAttribute('class', 'flow-line');
    path.setAttribute('d', `M150 ${startY} C220 ${startY} 230 153 286 153`);
    path.setAttribute('fill', 'none');
    path.setAttribute('stroke', pair[0]);
    path.setAttribute('stroke-width', '2.5');
    path.setAttribute('stroke-linecap', 'round');
    flows.appendChild(path);
  });
}

function fillImportHelp(browsers) {
  const root = document.getElementById('import-help-steps');
  if (!root) return;
  root.replaceChildren();
  const list = document.createElement('ol');
  const items = (browsers && browsers.length)
    ? browsers
    : [{ id: '', name: 'Your other browser' }];
  for (const browser of items) {
    const item = document.createElement('li');
    item.textContent = (browser.name ? browser.name + ': ' : '') + (importHelp[browser.id] || 'Export passwords to a CSV file from that browser, then import the file in Whister.');
    list.appendChild(item);
  }
  root.appendChild(list);
}

function renderDetectedBrowsers(browsers) {
  const root = document.getElementById('browser-detect');
  if (!root) return;
  window.whisterDetectedBrowsers = browsers;
  renderImportScene(browsers);
  fillImportHelp(browsers);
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
    status.textContent = 'No installed browsers were found. You can import bookmarks from an HTML file.';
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
    if (browser.importKind === 'importer') {
      detail.textContent = browser.id === 'firefox'
        ? 'Bookmarks, history, and passwords'
        : 'Bookmarks';
    } else {
      detail.textContent = 'Bookmarks';
    }
    text.append(name, detail);
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'secondary-link';
    if (browser.importKind === 'importer') {
      button.textContent = 'Open Import';
      button.addEventListener('click', () => {
        if (!sendMessage('navigateToUrl', ['whister://settings/importData'])) {
          window.open('whister://settings/importData', '_blank');
        }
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
  document.body.classList.toggle('shield-live', currentStep === 4);
  if (currentStep === 5) {
    animateBangCount(window.whisterBangCount || 9973, true);
  }
}

const bangCountFormatter = new Intl.NumberFormat('en-US');
let bangCountFrame = 0;
function animateBangCount(target, fromZero) {
  const el = document.getElementById('bang-count-value');
  if (!el || !Number.isFinite(target)) return;
  window.clearTimeout(bangCountFrame);
  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  const end = Math.max(0, Math.round(target));
  if (reduceMotion) {
    el.textContent = bangCountFormatter.format(end);
    return;
  }
  const startValue = fromZero ? 0 : Number(String(el.textContent).replace(/[^0-9]/g, '')) || 0;
  const started = performance.now();
  const duration = 1100;
  const tick = (now) => {
    const t = Math.min(1, (now - started) / duration);
    const eased = 1 - Math.pow(1 - t, 3);
    const value = Math.round(startValue + (end - startValue) * eased);
    el.textContent = bangCountFormatter.format(value);
    if (t < 1) bangCountFrame = window.setTimeout(() => tick(performance.now()), 16);
  };
  el.textContent = bangCountFormatter.format(startValue);
  tick(started);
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

const bangsDownloadButton = document.getElementById('bangs-download');
if (bangsDownloadButton) {
  bangsDownloadButton.addEventListener('click', () => {
    const statusText = document.getElementById('bangs-status');
    bangsDownloadButton.disabled = true;
    if (statusText) {
      statusText.dataset.state = 'running';
      statusText.textContent = 'Updating bangs…';
    }
    if (!sendMessage('startBangsDownload')) {
      if (statusText) {
        statusText.dataset.state = 'error';
        statusText.textContent = 'Bangs updates are available in Whister setup. You can continue.';
      }
      bangsDownloadButton.disabled = false;
    }
  });
}

const importHelpOpen = document.getElementById('import-help-open');
const importHelpDialog = document.getElementById('import-help');
if (importHelpOpen && importHelpDialog) {
  fillImportHelp(window.whisterDetectedBrowsers || null);
  importHelpOpen.addEventListener('click', () => {
    fillImportHelp(window.whisterDetectedBrowsers || null);
    if (typeof importHelpDialog.showModal === 'function') {
      importHelpDialog.showModal();
    } else {
      importHelpDialog.setAttribute('open', '');
    }
    const close = importHelpDialog.querySelector('button');
    if (close) close.focus();
  });
  importHelpDialog.addEventListener('click', (event) => {
    if (event.target === importHelpDialog) importHelpDialog.close();
  });
  for (const link of importHelpDialog.querySelectorAll('a[data-webui-navigate]')) {
    link.addEventListener('click', (event) => {
      event.preventDefault();
      if (!sendMessage('navigateToUrl', [link.href])) {
        window.open(link.href, '_blank');
      }
    });
  }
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

if (document.getElementById('browser-detect')) {
  if (!sendMessage('detectInstalledBrowsers')) {
    renderDetectedBrowsers(null);
  }
}
if (document.getElementById('bangs-download')) {
  sendMessage('getBangsDownloadStatus');
}
