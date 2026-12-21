



const filter = document.getElementById('filter');
const empty = document.getElementById('empty');
const items = Array.from(document.querySelectorAll('.card, .row'));
const sections = Array.from(document.querySelectorAll('section'));
const controls = Array.from(document.querySelectorAll('[data-key]'));
let weatherCandidates = [];

function updateToolbarPreview(enabled, mode = 0) {
  const preview = document.querySelector('.toolbar-preview');
  if (preview) {
    preview.dataset.mode = String(mode);
    preview.dataset.preview = mode === 1 || (mode === 0 && !enabled) ? 'visible' : 'hidden';
  }
}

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
  },

  onWeather(status, messageOrWeather) {
    const statusElement = document.getElementById('weather-status');
    if (!statusElement) return;
    statusElement.dataset.state = status === 'ok' ? 'success' : status === 'setup_required' ? '' : 'error';
    if (status === 'ok' && messageOrWeather && messageOrWeather.location) {
      statusElement.textContent = `Weather saved for ${messageOrWeather.location}.`;
      return;
    }
    statusElement.textContent = typeof messageOrWeather === 'string' ?
      messageOrWeather : 'Weather could not be loaded. You can try again or skip it.';
  },

  onWeatherCandidates(candidates) {
    const candidatesPanel = document.getElementById('weather-candidates');
    const candidateSelect = document.getElementById('weather-candidate-select');
    const statusElement = document.getElementById('weather-status');
    if (!candidatesPanel || !candidateSelect || !Array.isArray(candidates)) return;
    weatherCandidates = [];
    candidateSelect.replaceChildren();
    for (const candidate of candidates) {
      if (!candidate || typeof candidate.name !== 'string') continue;
      weatherCandidates.push(candidate);
      const option = document.createElement('option');
      option.textContent = [candidate.name, candidate.region, candidate.country]
        .filter(Boolean).join(', ');
      option.value = String(weatherCandidates.length - 1);
      candidateSelect.appendChild(option);
    }
    candidatesPanel.hidden = candidateSelect.options.length === 0;
    if (statusElement) {
      statusElement.dataset.state = '';
      statusElement.textContent = candidateSelect.options.length > 0 ?
        'Several places matched. Choose the one you mean.' :
        'No matching places were found.';
    }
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
    updateToolbarPreview(
      Boolean(values['whister.dynamic_tab_strip']),
      Number(values['whister.top_bar_mode'] ?? 0));
    applyTheme(values['browser.theme.color_scheme2']);
  },
  onUpdateCheckResult(status, version, installerUrl, sha256, size) {
    const button = document.getElementById('check-updates-btn');
    const statusText = document.getElementById('update-status-text');
    const downloadRow = document.getElementById('update-download-row');
    const downloadButton = document.getElementById('download-verify-btn');
    const installRow = document.getElementById('update-install-row');
    const latestLink = document.getElementById('latest-build-link');
    const notice = document.getElementById('update-available-notice');
    const noticeTitle = document.getElementById('update-notice-title');
    const noticeText = document.getElementById('update-notice-text');
    const noticeAction = document.getElementById('update-notice-action');
    if (!button || !statusText || !downloadRow || !downloadButton ||
        !installRow || !latestLink) return;

    button.classList.remove('loading');
    button.disabled = false;
    if (notice) notice.hidden = true;
    switch (status) {
      case 'up_to_date':
        statusText.textContent = `Whister is up to date (version ${version}).`;
        latestLink.href = 'https://beta-updates.whisterbrowser.com/';
        latestLink.textContent = 'Get latest build';
        downloadRow.hidden = true;
        installRow.hidden = true;
        break;
      case 'update_available':
        statusText.textContent = `Whister ${version} is available. Installer actions remain paused while release validation completes.`;
        latestLink.href = installerUrl;
        latestLink.textContent = `Download ${version}`;
        downloadRow.hidden = false;
        installRow.hidden = true;
        downloadButton.disabled = true;
        downloadButton.dataset.expectedHash = sha256;
        downloadButton.dataset.expectedSize = String(size);
        if (notice && noticeTitle && noticeText && noticeAction) {
          noticeTitle.textContent = `Whister ${version} is available`;
          noticeText.textContent = 'Automatic updates are paused. Review and verify the release before downloading.';
          notice.hidden = false;
          noticeAction.onclick = () => {
            document.getElementById('update-download-row')?.scrollIntoView({behavior: 'smooth', block: 'center'});
          };
        }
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

  onUpdateDownloadResult(status, version, hash) {
    const statusText = document.getElementById('update-status-text');
    const downloadButton = document.getElementById('download-verify-btn');
    const checkButton = document.getElementById('check-updates-btn');
    const downloadRow = document.getElementById('update-download-row');
    const installRow = document.getElementById('update-install-row');
    const hashText = document.getElementById('update-sha256');
    if (!statusText || !downloadButton || !checkButton || !downloadRow || !installRow ||
        !hashText) return;

    downloadButton.disabled = true;
    downloadButton.classList.toggle('loading', status === 'downloading');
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
    if (el.dataset.key === 'whister.dynamic_tab_strip') {
      updateToolbarPreview(
        Boolean(value),
        Number(document.querySelector('[data-key="whister.top_bar_mode"]')?.value || 0));
    } else if (el.dataset.key === 'whister.top_bar_mode') {
      updateToolbarPreview(
        Boolean(document.querySelector('[data-key="whister.dynamic_tab_strip"]')?.checked),
        Number(value));
    }
    sendMessage('setSetting', [el.dataset.key, value]);
  });
}

const updateCheckStorageKey = 'whister.updates.lastCheck';
const updateCheckInterval = 24 * 60 * 60 * 1000;
function maybeCheckForUpdates() {
  const lastCheck = Number(localStorage.getItem(updateCheckStorageKey) || 0);
  if (Date.now() - lastCheck >= updateCheckInterval) {
    localStorage.setItem(updateCheckStorageKey, String(Date.now()));
    sendMessage('checkWhisterUpdates');
  }
}

sendMessage('getSettings');
sendMessage('getAboutInfo');
sendMessage('getSearchEngines');
maybeCheckForUpdates();
if (document.getElementById('weather-status')) {
  sendMessage('getWeather', [{mode: 'saved'}]);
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
    localStorage.setItem(updateCheckStorageKey, String(Date.now()));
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
    if (!window.confirm(
        'Install the verified Whister update now? The browser will close and the update will run quietly.')) {
      return;
    }
    installUpdateButton.classList.add('loading');
    installUpdateButton.disabled = true;
    sendMessage('installVerifiedWhisterUpdate');
  });
}

const steps = Array.from(document.querySelectorAll('.step'));
let currentStep = 0;

function showStep(index) {
  currentStep = Math.max(0, Math.min(steps.length - 1, index));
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
}

if (steps.length) {
  const progress = document.querySelector('.dots');
  if (progress) {
    progress.setAttribute('role', 'progressbar');
    progress.setAttribute('aria-valuemin', '1');
    progress.setAttribute('aria-valuemax', String(steps.length));
  }

  const weatherCity = document.getElementById('weather-city');
  const weatherCityButton = document.getElementById('weather-city-button');
  const weatherLocationButton = document.getElementById('weather-location-button');
  const weatherCandidatesPanel = document.getElementById('weather-candidates');
  const weatherCandidateSelect = document.getElementById('weather-candidate-select');
  const weatherCandidateButton = document.getElementById('weather-candidate-button');
  if (weatherCityButton && weatherCity) {
    weatherCityButton.addEventListener('click', () => {
      const city = weatherCity.value.trim();
      if (!city) {
        window.whisterSettings.onWeather('error', 'Enter a city name first.');
        weatherCity.focus();
        return;
      }
      weatherCityButton.disabled = true;
      if (weatherCandidatesPanel) weatherCandidatesPanel.hidden = true;
      sendMessage('getWeather', [{mode: 'city', city}]);
      window.setTimeout(() => { weatherCityButton.disabled = false; }, 12000);
    });
  }

  if (weatherCandidateButton && weatherCandidateSelect) {
    weatherCandidateButton.addEventListener('click', () => {
      const candidate = weatherCandidates[Number(weatherCandidateSelect.value)];
      if (!candidate) return;
      weatherCandidateButton.disabled = true;
      sendMessage('getWeather', [{
        mode: 'city',
        location: [candidate.name, candidate.region, candidate.country]
          .filter(Boolean).join(', '),
        latitude: candidate.latitude,
        longitude: candidate.longitude
      }]);
      window.setTimeout(() => { weatherCandidateButton.disabled = false; }, 12000);
    });
  }

  if (weatherLocationButton) {
    weatherLocationButton.addEventListener('click', () => {
      if (!navigator.geolocation ||
          typeof navigator.geolocation.getCurrentPosition !== 'function') {
        window.whisterSettings.onWeather(
          'error', 'Precise location is unavailable in this setup page.');
        return;
      }
      weatherLocationButton.disabled = true;
      window.whisterSettings.onWeather(
        'setup_required', 'Waiting for your location permission…');
      try {
        navigator.geolocation.getCurrentPosition(
          position => {
            sendMessage('getWeather', [{
              mode: 'precise',
              latitude: position.coords.latitude,
              longitude: position.coords.longitude
            }]);
            window.setTimeout(() => { weatherLocationButton.disabled = false; }, 12000);
          },
          error => {
            weatherLocationButton.disabled = false;
            const message = error && error.code === error.PERMISSION_DENIED ?
              'Location permission was denied. You can use a city instead.' :
              'We could not determine your location. You can use a city instead.';
            window.whisterSettings.onWeather('error', message);
          },
          {enableHighAccuracy: true, maximumAge: 300000, timeout: 10000});
      } catch (error) {
        weatherLocationButton.disabled = false;
        window.whisterSettings.onWeather(
          'error', 'Precise location is unavailable. You can use a city instead.');
      }
    });
  }
  for (const button of document.querySelectorAll('[data-next]')) {
    button.addEventListener('click', () => showStep(currentStep + 1));
  }
  for (const button of document.querySelectorAll('[data-back]')) {
    button.addEventListener('click', () => showStep(currentStep - 1));
  }
  showStep(0);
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
