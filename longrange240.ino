/*
  ESP32 Long Range Locator - Firmware v2.4.0
  Board: ESP32 DevKit (38-pin variant; GPIO numbers shown)
  LCD: 16x2 I2C, address 0x3F

  IMPORTANT: This firmware is a profile selector and analog-threshold alert.
  A generic ESP32 and single analog input cannot identify gold, silver, diamond,
  water, toxins, tunnels, or other targets. It only detects a change in the
  attached sensor's analog output. Colors and PWM tones identify the selected
  UI profile; they do not prove material identity. Use appropriate validated
  sensor hardware and safe field procedures. Never approach suspected explosives.

  Required Arduino library: LiquidCrystal_I2C compatible with init()/backlight().
  Compatible with Arduino-ESP32 core 2.x and 3.x (LEDC API selected by version).
*/

#include <Arduino.h>
#include <Wire.h>
#include <LiquidCrystal_I2C.h>
#include <Preferences.h>
#include <WiFi.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <cstdlib>
#if __has_include(<esp_arduino_version.h>)
  #include <esp_arduino_version.h>
#endif

#define FW_VERSION "2.4.0"

// GPIO assignments for 38-pin ESP32 DevKit
constexpr uint8_t PIN_PREV = 25;
constexpr uint8_t PIN_NEXT = 26;
constexpr uint8_t PIN_OK = 27;
constexpr uint8_t PIN_GROUND_BALANCE = 33;
constexpr uint8_t PIN_BUZZER = 14; // passive piezo
constexpr uint8_t PIN_RED = 16;
constexpr uint8_t PIN_GREEN = 17;
constexpr uint8_t PIN_BLUE = 18;
constexpr uint8_t SENSOR_PIN = 34; // ADC1 input-only; 0-3.3V
constexpr uint8_t PIN_SDA = 21;
constexpr uint8_t PIN_SCL = 22;
constexpr uint8_t LCD_ADDR = 0x3F;
constexpr uint8_t LCD_COLS = 16;
constexpr uint8_t LCD_ROWS = 2;

// LEDC settings
constexpr uint8_t BUZZER_CHANNEL = 0;
constexpr uint8_t BUZZER_RESOLUTION_BITS = 10;
constexpr uint16_t STARTUP_BEEP_HZ = 1200;
constexpr uint16_t FREQUENCY_MIN_HZ = 100;
constexpr uint16_t FREQUENCY_MAX_HZ = 5000;
constexpr uint16_t TX_FREQUENCY_MIN_HZ = 1000;
constexpr uint16_t TX_FREQUENCY_MAX_HZ = 12000;
constexpr uint16_t BUZZER_MAX_DUTY = (1U << BUZZER_RESOLUTION_BITS) - 1U;
constexpr uint16_t BUZZER_NORMAL_DUTY = BUZZER_MAX_DUTY / 2;
constexpr uint16_t BUZZER_IDLE_DUTY = BUZZER_MAX_DUTY / 8;
constexpr uint32_t IDLE_BEEP_PERIOD_MS = 2500;
constexpr uint32_t IDLE_BEEP_LENGTH_MS = 40;
constexpr uint32_t DETECTION_LED_BLINK_MS = 250;
constexpr bool RGB_COMMON_ANODE = false;
constexpr uint32_t DEBOUNCE_MS = 35;
constexpr uint32_t DETECT_COOLDOWN_MS = 1200;
constexpr uint32_t SAMPLE_INTERVAL_MS = 40;
constexpr uint16_t CALIBRATION_SAMPLES = 32;
constexpr uint8_t GROUND_BALANCE_SAMPLES = 64;
constexpr char AP_SSID[] = "Locator-ESP32";
constexpr char AP_PASSWORD[] = "LocateMe123";
constexpr uint8_t HISTORY_LENGTH = 64;

struct TargetProfile {
  const char *name;
  uint8_t r, g, b;
  uint16_t frequencyHz;
  uint16_t threshold;
};

const TargetProfile targets[] = {
  {"Gold",      255, 150,   0,  880, 220},
  {"Silver",    180, 210, 255,  988, 240},
  {"Diamond",   120, 255, 255, 1319, 260},
  {"Tunnel",      0,  80, 255,  440, 200},
  {"Platinum",  230, 230, 255, 1175, 230},
  {"Aluminum",  180, 255, 180,  784, 210},
  {"Bomb",      255,   0,   0,  220, 300},
  {"Bronze",    205, 100,  35,  659, 220},
  {"Water",       0, 100, 255,  523, 180},
  {"Poison",    100, 255,   0,  330, 280},
  {"Iron",      255,  40,   0,  740, 220},
 /* {"Shard",     255,   0, 180, 1047, 240},
  {"pb",        150, 100, 255,  587, 220},*/
  {"Magnet",      0, 255, 120,  932, 200},
  {"Alkitran",  255,  80, 100,  392, 260}
};
constexpr uint8_t TARGET_COUNT = sizeof(targets) / sizeof(targets[0]);
constexpr uint16_t THRESHOLD_MIN = 20;
constexpr uint16_t THRESHOLD_MAX = 4095;
uint16_t targetThresholds[TARGET_COUNT] = {};
uint16_t targetFrequencies[TARGET_COUNT] = {};
uint16_t targetTxFrequencies[TARGET_COUNT] = {};

uint16_t trimmedMean(uint16_t *samples, size_t count, size_t trimEachSide) {
  if (count == 0 || trimEachSide * 2 >= count) return 0;
  for (size_t i = 1; i < count; ++i) {
    uint16_t value = samples[i];
    size_t j = i;
    while (j > 0 && samples[j - 1] > value) {
      samples[j] = samples[j - 1];
      --j;
    }
    samples[j] = value;
  }
  uint32_t sum = 0;
  for (size_t i = trimEachSide; i < count - trimEachSide; ++i) sum += samples[i];
  return (uint16_t)(sum / (count - trimEachSide * 2));
}

// Rearranged Dashboard HTML placed cleanly before web server handlers
const char DASHBOARD_HTML[] PROGMEM = R"LOCATORHTML(
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>ESP32 Locator v2.4.0</title>
<style>
  *{box-sizing:border-box}
  body{font:16px/1.4 system-ui,-apple-system,sans-serif;background:#0d1520;color:#eef4ff;margin:0 auto;padding:14px;max-width:760px}
  header{display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:8px;margin-bottom:10px}
  h1{font-size:1.3rem;margin:0}
  .pill{background:#1c2d42;border:1px solid #2e4866;border-radius:999px;padding:4px 10px;font-size:.82rem;color:#9ed0ff}
  .tabs{display:flex;gap:8px;margin:10px 0}
  .tabs button{flex:1}
  .card{background:#162231;border:1px solid #24364d;border-radius:12px;padding:14px;margin:12px 0}
  .card-title{font-weight:700;margin-bottom:8px;display:block}
  button,select,input{font:inherit;padding:10px 12px;border-radius:8px;border:0}
  button,select{background:#26466d;color:#fff;cursor:pointer}
  button:active{transform:scale(.99)}
  button.primary{background:#137a63}
  button.warn{background:#8a6214}
  button.danger{background:#7d2626}
  input{width:100%;background:#0d1520;color:#eef4ff;border:1px solid #334e6e;margin-bottom:8px}
  .row{display:flex;flex-wrap:wrap;gap:8px;align-items:center}
  .grid-2{display:grid;grid-template-columns:1fr 1fr;gap:8px}
  .big{font-size:1.15rem;font-weight:700}
  .muted{color:#9fb0c4;font-size:.9rem}
  .status-box{background:#0f1926;border-left:4px solid #137a63;padding:8px 10px;border-radius:6px;margin-top:8px;font-size:.9rem}
  canvas{width:100%;height:210px;background:#0a111a;border-radius:8px;display:block;margin-top:8px}
  #dot{display:inline-block;width:14px;height:14px;border-radius:50%;margin-right:8px;vertical-align:middle;border:1px solid #fff3}
  a{color:#56ddbd;text-decoration:none}
</style>
</head>
<body>

<header>
  <h1>ESP32 Long Range Locator</h1>
  <span class="pill" id="verBadge">FW v2.4.0 · 192.168.4.1</span>
</header>
<div class="muted" id="net">Connecting to 192.168.4.1…</div>

<div class="tabs">
  <button id="functionsTab" class="primary" onclick="showTab('functions')">Dashboard &amp; Wi-Fi</button>
  <button id="remoteTab" onclick="showTab('remote')">Remote Controls</button>
</div>

<section id="functionsView">
  <div class="card">
    <div><span id="dot"></span><span class="big" id="mode">Loading…</span></div>
    <div class="muted" style="margin-top:8px">
      Target profile:
      <select id="target" onchange="cmd('select',this.value)" style="margin-left:6px"></select>
    </div>
    <p id="stats" style="margin:10px 0 0">Waiting for sensor reading…</p>
  </div>

  <div class="card">
    <span class="card-title">Gain / Detection Threshold (Software)</span>
    <div class="muted">Applies to the profile selected above. Lower ADC threshold = more sensitive; higher = less sensitive. This changes the software trigger,.</div>
    <input id="thresholdSlider" type="range" min="20" max="4095" step="1" value="220" oninput="thresholdChanged()" aria-label="Detection threshold in ADC counts">
    <div class="row">
      <span class="big" id="thresholdValue">220 ADC counts</span>
      <button class="primary" type="button" onclick="saveThreshold()">Apply &amp; Save Threshold</button>
    </div>
    <div class="status-box" id="thresholdStatus">Choose a threshold, then tap Apply &amp; Save.</div>
  </div>

  <div class="card">
    <span class="card-title">Profile Beep Frequency</span>
    <div class="muted">Sets the passive piezo tone for button feedback and detection on the profile selected above. sensor or coil-transmitter frequency. Range: 100–12000 Hz.</div>
    <input id="frequencySlider" type="range" min="100" max="5000" step="1" value="880" oninput="frequencyChanged()" aria-label="Profile buzzer frequency in hertz">
    <div class="row">
      <span class="big" id="frequencyValue">880 Hz</span>
      <button class="primary" type="button" onclick="saveFrequency()">Apply &amp; Save Frequency</button>
    </div>
    <div class="status-box" id="frequencyStatus">Choose a tone, then tap Apply &amp; Save.</div>
    <div class="muted" style="margin-top:8px">When calibrated with no detection, a short soft reference beep sounds about every 2.5 seconds. During detection, the selected tone stays on and the profile color blinks until the signal drops below the release level.</div>
  </div>

  <div class="card">
    <span class="card-title">Profile TX Frequency Setting (Configuration Only)</span>
    <div class="muted">Stores a per-profile transmitter-frequency target from 1,000 to 12,000 Hz.</div>
    <input id="txFrequencySlider" type="range" min="1000" max="12000" step="10" value="12000" oninput="txFrequencyChanged()" aria-label="Transmitter frequency setting in hertz">
    <div class="row"><span class="big" id="txFrequencyValue">12000 Hz</span><button class="primary" type="button" onclick="saveTxFrequency()">Apply &amp; Save TX Setting</button></div>
    <div class="status-box" id="txFrequencyStatus">This is a saved configuration label only;.</div>
  </div>

  <div class="card">
    <span class="card-title">Live Anomaly Indicator</span>
    <div class="muted">Shows signal deviation relative to the selected software threshold. It indicates a sensor signal change, not the identity or composition of a target.</div>
    <div class="big" id="anomalyStatus">Waiting for sensor calibration…</div>
    <progress id="anomalyBar" max="200" value="0" style="width:100%;height:18px;margin-top:8px"></progress>
    <div class="muted" id="anomalyRatio">0% of threshold</div>
  </div>

  <div class="card"><span class="card-title">Resistivity</span><div class="status-box">. GPIO34 provides one sensor-voltage input only; .</div></div>

  <div class="card">
    <span class="card-title">Signal Deviation — Active Target</span>
    <div class="muted">ADC counts from ground baseline (dashed line = trigger threshold)</div>
    <canvas id="plot" width="720" height="250"></canvas>
  </div>

  <div class="card">
    <span class="card-title">Router Wi-Fi &amp; Password Setup</span>
    <div class="muted" id="savedCreds">Checking saved Wi-Fi credentials…</div>
    <form onsubmit="saveWifi(event)" style="margin-top:8px">
      <input id="ssid" maxlength="32" placeholder="Router Wi-Fi Name (SSID)" autocomplete="username" required>
      <input id="wifiPassword" type="password" maxlength="64" placeholder="Router Wi-Fi Password (leave empty if open)" autocomplete="current-password">
      <div class="row">
        <button class="primary" type="submit">Save &amp; Connect</button>
        <button class="warn" type="button" onclick="disableWifi()">AP Only Mode</button>
      </div>
    </form>
    <div class="status-box" id="wifiStatus">AP Active at http://192.168.4.1/ (Use HTTP, not HTTPS)</div>
    <div id="routerLink" style="margin-top:8px;display:none"></div>
  </div>
</section>

<section id="remoteView" style="display:none">
  <div class="card">
    <span class="card-title">Physical Button Remote</span>
    <p class="muted">Mirrors the 4 hardware pushbuttons on the ESP32 unit.</p>
    <div class="grid-2">
      <button onclick="cmd('prev')">◀ Previous Target</button>
      <button onclick="cmd('next')">Next Target ▶</button>
      <button class="primary" onclick="cmd('save')">OK / Save Mode</button>
      <button class="warn" onclick="cmd('balance')">Ground Balance</button>
    </div>
  </div>
</section>

<script>
const $ = id => document.getElementById(id);
let profiles = [];
let pendingNoticeUntil = 0;
let thresholdDirty = false;
let frequencyDirty = false;
let txFrequencyDirty = false;
let lastPreviewIndex = null;

function showTab(which) {
  const isFn = which === 'functions';
  $('functionsView').style.display = isFn ? 'block' : 'none';
  $('remoteView').style.display = isFn ? 'none' : 'block';
  $('functionsTab').className = isFn ? 'primary' : '';
  $('remoteTab').className = isFn ? '' : 'primary';
}

async function cmd(action, value) {
  if (action === 'select') {
    thresholdDirty = false;
    frequencyDirty = false;
    txFrequencyDirty = false;
  }
  try {
    let url = '/api/cmd?action=' + encodeURIComponent(action);
    if (value !== undefined) url += '&value=' + encodeURIComponent(value);
    const r = await fetch(url, { cache: 'no-store' });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    await refresh();
  } catch (e) {
    $('net').textContent = 'Command error: check Wi-Fi connection to Locator-ESP32 and open http://192.168.4.1/';
  }
}

function thresholdChanged() {
  thresholdDirty = true;
  const value = Number($('thresholdSlider').value);
  $('thresholdValue').textContent = value + ' ADC counts';
  $('thresholdStatus').textContent = 'Unsaved change. Tap Apply & Save to store this threshold.';
}

async function saveThreshold() {
  const value = Number($('thresholdSlider').value);
  $('thresholdStatus').textContent = 'Applying threshold…';
  try {
    const r = await fetch('/api/cmd?action=threshold&value=' + encodeURIComponent(value), { cache: 'no-store' });
    const message = await r.text();
    if (!r.ok) throw new Error(message || ('HTTP ' + r.status));
    thresholdDirty = false;
    $('thresholdStatus').textContent = message;
    await refresh();
  } catch (e) {
    $('thresholdStatus').textContent = 'Could not save threshold: ' + e.message;
  }
}

function frequencyChanged() {
  frequencyDirty = true;
  const value = Number($('frequencySlider').value);
  $('frequencyValue').textContent = value + ' Hz';
  $('frequencyStatus').textContent = 'Unsaved change. Tap Apply & Save to store this frequency.';
}

async function saveFrequency() {
  const value = Number($('frequencySlider').value);
  $('frequencyStatus').textContent = 'Applying frequency…';
  try {
    const r = await fetch('/api/cmd?action=frequency&value=' + encodeURIComponent(value), { cache: 'no-store' });
    const message = await r.text();
    if (!r.ok) throw new Error(message || ('HTTP ' + r.status));
    frequencyDirty = false;
    $('frequencyStatus').textContent = message;
    await refresh();
  } catch (e) {
    $('frequencyStatus').textContent = 'Could not save frequency: ' + e.message;
  }
}

function txFrequencyChanged() {
  txFrequencyDirty = true;
  const value = Number($('txFrequencySlider').value);
  $('txFrequencyValue').textContent = value + ' Hz';
  $('txFrequencyStatus').textContent = 'Unsaved TX frequency setting; it does not drive the transmitter.';
}

async function saveTxFrequency() {
  const value = Number($('txFrequencySlider').value);
  $('txFrequencyStatus').textContent = 'Saving TX frequency setting…';
  try {
    const r = await fetch('/api/cmd?action=txfrequency&value=' + encodeURIComponent(value), { cache: 'no-store' });
    const message = await r.text();
    if (!r.ok) throw new Error(message || ('HTTP ' + r.status));
    txFrequencyDirty = false;
    $('txFrequencyStatus').textContent = message;
    await refresh();
  } catch (e) {
    $('txFrequencyStatus').textContent = 'Could not save TX setting: ' + e.message;
  }
}

async function saveWifi(e) {
  e.preventDefault();
  // SSIDs are exact strings; do not trim intentional leading/trailing spaces.
  const ssidVal = $('ssid').value;
  const passVal = $('wifiPassword').value;
  $('wifiStatus').textContent = 'Saving "' + ssidVal + '" and password, connecting…';
  pendingNoticeUntil = Date.now() + 7000;
  try {
    const body = new URLSearchParams({ ssid: ssidVal, password: passVal });
    const r = await fetch('/api/wifi', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body
    });
    $('wifiStatus').textContent = await r.text();
    $('wifiPassword').value = '';
    await refresh();
  } catch (e) {
    $('wifiStatus').textContent = 'Failed to save Wi-Fi. Stay on Locator-ESP32 and retry.';
  }
}

async function disableWifi() {
  $('wifiStatus').textContent = 'Switching to AP-Only mode…';
  pendingNoticeUntil = Date.now() + 5000;
  try {
    const body = new URLSearchParams({ ssid: '', password: '' });
    const r = await fetch('/api/wifi', {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body
    });
    $('wifiStatus').textContent = await r.text();
    await refresh();
  } catch (e) {
    $('wifiStatus').textContent = 'Could not switch to AP-Only mode.';
  }
}

function drawGraph(points, thresh) {
  const c = $('plot'), ctx = c.getContext('2d'), w = c.width, h = c.height;
  ctx.clearRect(0, 0, w, h);
  ctx.strokeStyle = '#25364d';
  ctx.lineWidth = 1;
  for (let i = 0; i < 5; i++) {
    const y = 12 + i * (h - 32) / 4;
    ctx.beginPath();
    ctx.moveTo(40, y);
    ctx.lineTo(w - 10, y);
    ctx.stroke();
  }
  const maxVal = Math.max(thresh * 1.5, 100, ...points);
  const yTh = h - 20 - (thresh / maxVal) * (h - 36);
  ctx.strokeStyle = '#ffbb55';
  ctx.setLineDash([6, 5]);
  ctx.beginPath();
  ctx.moveTo(40, yTh);
  ctx.lineTo(w - 10, yTh);
  ctx.stroke();
  ctx.setLineDash([]);
  ctx.fillStyle = '#ffcf83';
  ctx.font = '12px system-ui';
  ctx.fillText('Threshold: ' + thresh, 44, Math.max(15, yTh - 5));

  if (points.length > 0) {
    ctx.strokeStyle = '#56ddbd';
    ctx.lineWidth = 2;
    ctx.beginPath();
    points.forEach((v, i) => {
      const px = 40 + i * ((w - 52) / Math.max(1, points.length - 1));
      const py = h - 20 - (v / maxVal) * (h - 36);
      if (i === 0) ctx.moveTo(px, py);
      else ctx.lineTo(px, py);
    });
    ctx.stroke();
  }
  ctx.fillStyle = '#9fb0c4';
  ctx.fillText('0', 12, h - 16);
  ctx.fillText('Delta', 6, 14);
}

async function refresh() {
  try {
    const r = await fetch('/api/state', { cache: 'no-store' });
    const d = await r.json();
    if (lastPreviewIndex !== null && d.preview !== lastPreviewIndex) {
      thresholdDirty = false;
      frequencyDirty = false;
      txFrequencyDirty = false;
      $('thresholdStatus').textContent = 'Showing the saved threshold for the selected profile.';
      $('frequencyStatus').textContent = 'Showing the saved tone frequency for the selected profile.';
      $('txFrequencyStatus').textContent = 'Showing the saved TX setting. Configuration only; no transmitter output is generated.';
    }
    lastPreviewIndex = d.preview;
    $('verBadge').textContent = 'FW v' + d.version + ' · ' + d.apIp;
    $('net').textContent = 'AP ' + d.apIp + (d.staConnected ? ' · Router ' + d.staIp + ' (' + d.savedSsid + ') · ' + d.rssi + ' dBm' : ' · AP Standalone Active');
    $('savedCreds').textContent = d.savedSsid
      ? 'Saved Router: ' + d.savedSsid + ' · Password: ' + (d.hasPassword ? 'Saved (hidden)' : 'Open network')
      : 'No router Wi-Fi configured (AP-only mode).';

    if (Date.now() > pendingNoticeUntil) {
      $('wifiStatus').textContent = d.wifiMessage;
    }
    if (d.staConnected && d.staIp && d.staIp !== '0.0.0.0') {
      $('routerLink').style.display = 'block';
      $('routerLink').innerHTML = 'Router URL: <a href="http://' + d.staIp + '/" target="_blank">http://' + d.staIp + '/</a>';
    } else {
      $('routerLink').style.display = 'none';
    }

    profiles = d.profiles || [];
    if ($('target').options.length !== profiles.length) {
      $('target').innerHTML = profiles.map((p, i) => `<option value="${i}">${p.name}</option>`).join('');
    }
    $('target').value = d.preview;
    if (!thresholdDirty) {
      $('thresholdSlider').value = d.previewThreshold;
      $('thresholdValue').textContent = d.previewThreshold + ' ADC counts';
    }
    if (!frequencyDirty) {
      $('frequencySlider').value = d.previewFrequency;
      $('frequencyValue').textContent = d.previewFrequency + ' Hz';
    }
    if (!txFrequencyDirty) {
      $('txFrequencySlider').value = d.previewTxFrequency;
      $('txFrequencyValue').textContent = d.previewTxFrequency + ' Hz';
    }
    $('mode').textContent = d.name + (d.ready ? ' (Active)' : ' · Calibrating…');
    $('dot').style.background = d.color;
    $('stats').textContent = `ADC: ${d.reading} · Baseline: ${d.baseline} · Deviation: ${d.delta} · Threshold: ${d.threshold} · Tone: ${d.frequency} Hz · ${d.detect ? 'DETECTION' : 'Monitoring'}`;
    const ratio = d.threshold > 0 ? d.delta / d.threshold : 0;
    $('anomalyBar').value = Math.min(200, Math.round(ratio * 100));
    $('anomalyRatio').textContent = Math.round(ratio * 100) + '% of threshold · Deviation ' + d.delta + ' / ' + d.threshold + ' ADC counts';
    $('anomalyStatus').textContent = !d.ready ? 'Calibrating — anomaly status unavailable' : (d.detect ? 'Threshold crossed — signal anomaly detected' : (ratio >= 0.67 ? 'Near threshold — watch the signal' : 'Below detection threshold'));
    drawGraph(d.history || [], d.threshold);
  } catch (e) {
    $('net').textContent = 'Disconnected — make sure Wi-Fi is connected to Locator-ESP32 and open http://192.168.4.1/';
  }
}

refresh();
setInterval(refresh, 1000);
</script>
</body>
</html>
)LOCATORHTML";

LiquidCrystal_I2C *lcd = nullptr;
uint8_t activeLcdAddress = 0;
Preferences prefs;
bool prefsReady = false;
WebServer server(80);
DNSServer dnsServer;
bool dashboardRunning = false;
bool staConfigured = false;
bool staWasConnected = false;
uint32_t lastStaAttemptAt = 0;
String routerSsid;
String routerPassword;
String lastWifiMessage = "AP ready at http://192.168.4.1/ (use HTTP, not HTTPS).";

struct ButtonState {
  uint8_t pin;
  bool stableState;
  bool lastReading;
  uint32_t lastChange;
  bool pressedEvent;
};
ButtonState buttons[] = {
  {PIN_PREV, HIGH, HIGH, 0, false},
  {PIN_NEXT, HIGH, HIGH, 0, false},
  {PIN_OK, HIGH, HIGH, 0, false},
  {PIN_GROUND_BALANCE, HIGH, HIGH, 0, false}
};

uint8_t previewIndex = 0;
uint8_t selectedIndex = 0;
bool hasSavedMode = false;
bool sensorReady = false;
bool detectionActive = false;
bool alertToneOn = false;
bool alertLedOn = false;
bool idleBeepOn = false;
uint16_t baseline = 0;
uint32_t lastSampleAt = 0;
uint32_t lastDetectionAt = 0;
uint32_t lastDisplayAt = 0;
uint32_t alertStartedAt = 0;
uint32_t idleBeepStartedAt = 0;
uint32_t lastIdleBeepAt = 0;
uint32_t buttonBeepUntil = 0;
uint16_t lastReading = 0;
uint16_t lastDelta = 0;
uint16_t calibrationCount = 0;
uint16_t calibrationSamples[CALIBRATION_SAMPLES] = {};
uint16_t signalHistory[TARGET_COUNT][HISTORY_LENGTH] = {};
uint8_t historyWrite[TARGET_COUNT] = {};
uint8_t historyCount[TARGET_COUNT] = {};

void sendDashboardState();

void buzzerBegin() {
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
  ledcAttach(PIN_BUZZER, 2000, BUZZER_RESOLUTION_BITS);
  ledcWrite(PIN_BUZZER, 0);
#else
  ledcSetup(BUZZER_CHANNEL, 2000, BUZZER_RESOLUTION_BITS);
  ledcAttachPin(PIN_BUZZER, BUZZER_CHANNEL);
  ledcWrite(BUZZER_CHANNEL, 0);
#endif
}

void buzzerStart(uint16_t frequencyHz, uint16_t duty = BUZZER_NORMAL_DUTY) {
  if (frequencyHz == 0) return;
  if (duty > BUZZER_MAX_DUTY) duty = BUZZER_MAX_DUTY;
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
  ledcWriteTone(PIN_BUZZER, frequencyHz);
  ledcWrite(PIN_BUZZER, duty);
#else
  ledcWriteTone(BUZZER_CHANNEL, frequencyHz);
  ledcWrite(BUZZER_CHANNEL, duty);
#endif
}

void buzzerStop() {
#if defined(ESP_ARDUINO_VERSION_MAJOR) && ESP_ARDUINO_VERSION_MAJOR >= 3
  ledcWrite(PIN_BUZZER, 0);
#else
  ledcWrite(BUZZER_CHANNEL, 0);
#endif
}

void setRgb(uint8_t r, uint8_t g, uint8_t b) {
  if (RGB_COMMON_ANODE) {
    r = 255 - r;
    g = 255 - g;
    b = 255 - b;
  }
  analogWrite(PIN_RED, r);
  analogWrite(PIN_GREEN, g);
  analogWrite(PIN_BLUE, b);
}

void quietOutputs() {
  setRgb(0, 0, 0);
  buzzerStop();
}

void targetButtonFeedback(uint8_t profileIndex) {
  if (detectionActive || profileIndex >= TARGET_COUNT) return;
  const TargetProfile &p = targets[profileIndex];
  idleBeepOn = false;
  buzzerStart(targetFrequencies[profileIndex]);
  setRgb(p.r, p.g, p.b);
  buttonBeepUntil = millis() + 85;
}

void updateButtonBeep(uint32_t now) {
  if (!detectionActive && buttonBeepUntil != 0 && (int32_t)(now - buttonBeepUntil) >= 0) {
    buzzerStop();
    setRgb(0, 0, 0);
    buttonBeepUntil = 0;
  }
}

bool i2cDeviceResponds(uint8_t address) {
  Wire.beginTransmission(address);
  return Wire.endTransmission() == 0;
}

uint8_t findLcdAddress() {
  if (i2cDeviceResponds(LCD_ADDR)) return LCD_ADDR;
  for (uint8_t address = 0x20; address <= 0x27; ++address) {
    if (address != LCD_ADDR && i2cDeviceResponds(address)) return address;
  }
  for (uint8_t address = 0x38; address <= 0x3F; ++address) {
    if (address != LCD_ADDR && i2cDeviceResponds(address)) return address;
  }
  return 0;
}

void writeLine(uint8_t row, const char *text) {
  if (lcd == nullptr || row >= LCD_ROWS) return;
  lcd->setCursor(0, row);
  uint8_t i = 0;
  while (text[i] && i < LCD_COLS) lcd->print(text[i++]);
  while (i++ < LCD_COLS) lcd->print(' ');
}

void showWelcomeScreen() {
  writeLine(0, "SIGMA EMZ HUNTER TV");
  writeLine(1, "LOCATOR FW " FW_VERSION);
}

void showModeScreen() {
  char line[LCD_COLS + 1];
  snprintf(line, sizeof(line), "> %s", targets[previewIndex].name);
  writeLine(0, line);
  writeLine(1, hasSavedMode && previewIndex == selectedIndex ? "OK=Active N/P" : "OK=Save N/P");
}

void showStatusScreen(uint16_t reading) {
  char line[LCD_COLS + 1];
  snprintf(line, sizeof(line), "Mode:%s", targets[selectedIndex].name);
  writeLine(0, line);
  if (!sensorReady) {
    writeLine(1, "Sensor warming...");
  } else if (detectionActive) {
    snprintf(line, sizeof(line), "DETECT %u d%u", reading,
             (unsigned)std::abs((long)reading - (long)baseline));
    writeLine(1, line);
  } else {
    snprintf(line, sizeof(line), "Ready %u base%u", reading, baseline);
    writeLine(1, line);
  }
}

void startDetectionAlert(uint32_t now) {
  if (!hasSavedMode) return;
  detectionActive = true;
  alertStartedAt = now;
  alertToneOn = false;
  alertLedOn = false;
  buttonBeepUntil = 0;
  idleBeepOn = false;
}

void updateAlert(uint32_t now) {
  if (!detectionActive) return;
  const TargetProfile &profile = targets[selectedIndex];
  if (!alertToneOn) {
    buzzerStart(targetFrequencies[selectedIndex], BUZZER_NORMAL_DUTY);
    alertToneOn = true;
  }
  bool ledOn = (((now - alertStartedAt) / DETECTION_LED_BLINK_MS) % 2) == 0;
  if (ledOn != alertLedOn) {
    alertLedOn = ledOn;
    if (ledOn) setRgb(profile.r, profile.g, profile.b);
    else setRgb(0, 0, 0);
  }
}

void stopDetectionAlert(uint32_t now) {
  if (detectionActive || alertToneOn || alertLedOn) {
    detectionActive = false;
    quietOutputs();
    alertToneOn = false;
    alertLedOn = false;
    lastDetectionAt = now;
  }
}

void updateIdleBeep(uint32_t now) {
  bool signalOverThreshold = hasSavedMode && lastDelta >= targetThresholds[selectedIndex];
  bool blocked = !hasSavedMode || !sensorReady || detectionActive || buttonBeepUntil != 0 ||
                 signalOverThreshold || (now - lastDetectionAt < DETECT_COOLDOWN_MS);
  if (blocked) {
    if (idleBeepOn) {
      buzzerStop();
      idleBeepOn = false;
      lastIdleBeepAt = now;
    }
    return;
  }

  if (idleBeepOn) {
    if (now - idleBeepStartedAt >= IDLE_BEEP_LENGTH_MS) {
      buzzerStop();
      idleBeepOn = false;
      lastIdleBeepAt = now;
    }
  } else if (now - lastIdleBeepAt >= IDLE_BEEP_PERIOD_MS) {
    buzzerStart(targetFrequencies[selectedIndex], BUZZER_IDLE_DUTY);
    idleBeepOn = true;
    idleBeepStartedAt = now;
  }
}

void pollButtons(uint32_t now) {
  for (auto &button : buttons) {
    button.pressedEvent = false;
    bool reading = digitalRead(button.pin);
    if (reading != button.lastReading) {
      button.lastChange = now;
      button.lastReading = reading;
    }
    if ((now - button.lastChange) >= DEBOUNCE_MS && reading != button.stableState) {
      button.stableState = reading;
      if (button.stableState == LOW) button.pressedEvent = true;
    }
  }
}

void movePreview(int direction) {
  if (direction < 0) previewIndex = (previewIndex + TARGET_COUNT - 1) % TARGET_COUNT;
  else previewIndex = (previewIndex + 1) % TARGET_COUNT;
  showModeScreen();
  targetButtonFeedback(previewIndex);
}

void savePreviewMode(uint32_t now) {
  stopDetectionAlert(now);
  if (idleBeepOn) buzzerStop();
  idleBeepOn = false;
  selectedIndex = previewIndex;
  if (prefsReady) {
    prefs.putUChar("mode", selectedIndex);
  }
  hasSavedMode = true;
  detectionActive = false;
  alertToneOn = false;
  alertLedOn = false;
  quietOutputs();
  buttonBeepUntil = 0;
  sensorReady = false;
  baseline = 0;
  calibrationCount = 0;
  writeLine(0, "Mode saved:");
  char line[LCD_COLS + 1];
  snprintf(line, sizeof(line), "%s calibrating", targets[selectedIndex].name);
  writeLine(1, line);
  lastSampleAt = now;
  targetButtonFeedback(selectedIndex);
}

void performGroundBalance() {
  if (!hasSavedMode) return;
  stopDetectionAlert(millis());
  if (idleBeepOn) buzzerStop();
  idleBeepOn = false;
  uint16_t samples[GROUND_BALANCE_SAMPLES];
  for (uint8_t i = 0; i < GROUND_BALANCE_SAMPLES; ++i) {
    samples[i] = (uint16_t)analogRead(SENSOR_PIN);
    delay(2);
  }
  baseline = trimmedMean(samples, GROUND_BALANCE_SAMPLES, 4);
  sensorReady = true;
  calibrationCount = 0;
  detectionActive = false;
  alertToneOn = false;
  alertLedOn = false;
  lastDetectionAt = millis();
  lastDelta = 0;
  writeLine(0, "Ground balanced");
  char line[LCD_COLS + 1];
  snprintf(line, sizeof(line), "%s base %u", targets[selectedIndex].name, baseline);
  writeLine(1, line);
  targetButtonFeedback(selectedIndex);
}

void handleButtons(uint32_t now) {
  bool prev = buttons[0].pressedEvent;
  bool next = buttons[1].pressedEvent;
  bool ok = buttons[2].pressedEvent;
  bool balance = buttons[3].pressedEvent;
  if (prev) movePreview(-1);
  else if (next) movePreview(1);
  else if (ok) savePreviewMode(now);
  else if (balance) performGroundBalance();
}

void takeSensorSample(uint32_t now) {
  if (now - lastSampleAt < SAMPLE_INTERVAL_MS) return;
  lastSampleAt = now;
  uint16_t reading = analogRead(SENSOR_PIN);
  if (!hasSavedMode) return;

  if (!sensorReady) {
    calibrationSamples[calibrationCount++] = reading;
    if (calibrationCount >= CALIBRATION_SAMPLES) {
      baseline = trimmedMean(calibrationSamples, CALIBRATION_SAMPLES, 2);
      calibrationCount = 0;
      sensorReady = true;
      writeLine(0, "Mode selected:");
      char line[LCD_COLS + 1];
      snprintf(line, sizeof(line), "%s - READY", targets[selectedIndex].name);
      writeLine(1, line);
    }
    return;
  }

  uint16_t delta = (uint16_t)std::abs((long)reading - (long)baseline);
  lastReading = reading;
  lastDelta = delta;
  uint8_t mode = selectedIndex;
  signalHistory[mode][historyWrite[mode]] = delta;
  historyWrite[mode] = (historyWrite[mode] + 1) % HISTORY_LENGTH;
  if (historyCount[mode] < HISTORY_LENGTH) ++historyCount[mode];
  uint16_t activeThreshold = targetThresholds[selectedIndex];
  uint16_t releaseThreshold = (uint16_t)((activeThreshold * 2UL) / 3UL);
  if (!detectionActive && delta >= activeThreshold &&
      (now - lastDetectionAt) >= DETECT_COOLDOWN_MS) {
    startDetectionAlert(now);
  } else if (detectionActive && delta < releaseThreshold) {
    stopDetectionAlert(now);
  } else if (!detectionActive && delta < releaseThreshold) {
    baseline = (uint16_t)((baseline * 31UL + reading) / 32UL);
  }
  if (now - lastDisplayAt >= 250) {
    lastDisplayAt = now;
    showStatusScreen(reading);
  }
}

void beginRouterConnection(const String &ssid, const String &password) {
  routerSsid = ssid;
  routerPassword = password;
  staConfigured = routerSsid.length() != 0;
  staWasConnected = false;

  if (!staConfigured) {
    // Keep the already-running SoftAP intact; disable STA without Wi-Fi power-off
    // or clearing the driver's stored AP configuration.
    WiFi.setAutoReconnect(false);
    WiFi.disconnect(false, false);
    WiFi.mode(WIFI_AP);
    lastWifiMessage = "AP-only mode active at http://192.168.4.1/ (no router scanning).";
    Serial.println("AP-only mode enabled");
    return;
  }

  WiFi.mode(WIFI_AP_STA);
  WiFi.setAutoReconnect(true);
  WiFi.disconnect(false, false);
  delay(50);
  lastStaAttemptAt = millis();
  lastWifiMessage = "Connecting to " + routerSsid + "… (AP stays at http://192.168.4.1/)";
  Serial.print("Connecting to router SSID: ");
  Serial.println(routerSsid);
  WiFi.begin(routerSsid.c_str(), routerPassword.c_str());
}

void maintainRouterConnection(uint32_t now) {
  if (!staConfigured) return;
  if (WiFi.status() == WL_CONNECTED) {
    if (!staWasConnected) {
      staWasConnected = true;
      lastWifiMessage = "Connected to " + routerSsid + " · Router URL: http://" + WiFi.localIP().toString() + "/";
      Serial.print("Router connected; STA URL: http://");
      Serial.println(WiFi.localIP());
    }
    return;
  }
  if (staWasConnected) {
    staWasConnected = false;
    lastWifiMessage = "Router link lost; retrying " + routerSsid + " (AP at http://192.168.4.1/).";
    Serial.println("Router connection lost; AP dashboard remains active");
  }
  if (now - lastStaAttemptAt >= 30000UL) {
    lastStaAttemptAt = now;
    lastWifiMessage = "Retrying " + routerSsid + "… (Use AP Only if router is unavailable)";
    Serial.println("Retrying router Wi-Fi connection");
    WiFi.begin(routerSsid.c_str(), routerPassword.c_str());
  }
}

String escapeJson(const String &input) {
  String out;
  out.reserve(input.length() + 8);
  for (size_t i = 0; i < input.length(); ++i) {
    char c = input[i];
    if (c == '\\' || c == '"') {
      out += '\\';
      out += c;
    } else if (c == '\n') {
      out += "\\n";
    } else if (c == '\r') {
      out += "\\r";
    } else {
      out += c;
    }
  }
  return out;
}

void serveDashboardPage() {
  server.sendHeader("Cache-Control", "no-store, no-cache, must-revalidate, max-age=0");
  server.send_P(200, "text/html", DASHBOARD_HTML);
}

void startDashboard() {
  const IPAddress apIP(192, 168, 4, 1);
  const IPAddress subnet(255, 255, 255, 0);

  if (prefsReady) {
    routerSsid = prefs.getString("sta_ssid", "");
    routerPassword = prefs.getString("sta_pass", "");
  }

  // Start in WIFI_AP when no router is saved so SoftAP stays locked on channel 6
  WiFi.persistent(false);
  WiFi.mode(routerSsid.length() > 0 ? WIFI_AP_STA : WIFI_AP);
  WiFi.setSleep(false);

  if (!WiFi.softAPConfig(apIP, apIP, subnet)) {
    Serial.println("ERROR: softAPConfig failed");
  }
  if (!WiFi.softAP(AP_SSID, AP_PASSWORD, 6, false, 4)) {
    Serial.println("ERROR: dashboard AP failed to start");
    return;
  }

  IPAddress actualIP = WiFi.softAPIP();
  Serial.print("Dashboard Wi-Fi: ");
  Serial.println(AP_SSID);
  Serial.print("Dashboard URL: http://");
  Serial.println(actualIP);

  dnsServer.setErrorReplyCode(DNSReplyCode::NoError);
  if (!dnsServer.start(53, "*", apIP)) {
    Serial.println("WARNING: captive DNS did not start; open http://192.168.4.1/");
  }

  // Core routes + common Android/iOS/Windows captive portal probe endpoints
  server.on("/", HTTP_GET, serveDashboardPage);
  server.on("/generate_204", HTTP_GET, serveDashboardPage);
  server.on("/gen_204", HTTP_GET, serveDashboardPage);
  server.on("/hotspot-detect.html", HTTP_GET, serveDashboardPage);
  server.on("/library/test/success.html", HTTP_GET, serveDashboardPage);
  server.on("/connecttest.txt", HTTP_GET, serveDashboardPage);
  server.on("/ncsi.txt", HTTP_GET, serveDashboardPage);

  server.on("/health", HTTP_GET, []() {
    String health = "OK firmware=" FW_VERSION " ap=" + WiFi.softAPIP().toString();
    server.send(200, "text/plain", health);
  });

  server.on("/api/state", HTTP_GET, []() { sendDashboardState(); });

  server.on("/api/wifi", HTTP_POST, []() {
    if (!server.hasArg("ssid") || !server.hasArg("password")) {
      server.send(400, "text/plain", "SSID and password fields are required");
      return;
    }
    String ssid = server.arg("ssid");
    String password = server.arg("password");
    if (ssid.length() > 32 || password.length() > 64 ||
        (password.length() > 0 && password.length() < 8)) {
      server.send(400, "text/plain", "SSID must be 1-32 chars; password must be empty or 8-64 chars");
      return;
    }
    if (ssid.length() == 0) {
      if (prefsReady) {
        prefs.remove("sta_ssid");
        prefs.remove("sta_pass");
      }
      beginRouterConnection(String(), String());
      server.send(200, "text/plain", lastWifiMessage);
      return;
    }
    if (prefsReady) {
      prefs.putString("sta_ssid", ssid);
      prefs.putString("sta_pass", password);
    }
    beginRouterConnection(ssid, password);
    server.send(200, "text/plain", "Saved \"" + ssid + "\" and password. Connecting…");
  });

  server.on("/api/cmd", HTTP_GET, []() {
    if (!server.hasArg("action")) { server.send(400, "text/plain", "Missing action"); return; }
    String action = server.arg("action");
    if (action == "prev") movePreview(-1);
    else if (action == "next") movePreview(1);
    else if (action == "save") savePreviewMode(millis());
    else if (action == "balance") performGroundBalance();
    else if (action == "select") {
      if (!server.hasArg("value")) { server.send(400, "text/plain", "Missing target index"); return; }
      int index = server.arg("value").toInt();
      if (index < 0 || index >= TARGET_COUNT) { server.send(400, "text/plain", "Invalid target index"); return; }
      previewIndex = (uint8_t)index;
      showModeScreen();
      targetButtonFeedback(previewIndex);
    } else if (action == "threshold") {
      if (!server.hasArg("value")) { server.send(400, "text/plain", "Missing threshold value"); return; }
      long parsed = server.arg("value").toInt();
      if (parsed < THRESHOLD_MIN || parsed > THRESHOLD_MAX) {
        server.send(400, "text/plain", "Threshold must be between 20 and 4095 ADC counts");
        return;
      }
      uint16_t value = (uint16_t)parsed;
      targetThresholds[previewIndex] = value;
      char prefKey[8];
      snprintf(prefKey, sizeof(prefKey), "th%u", (unsigned)previewIndex);
      bool persisted = prefsReady && prefs.putUShort(prefKey, value) > 0;
      String message = String("Threshold for ") + targets[previewIndex].name + " set to " + String(value) + " ADC counts";
      if (!prefsReady) message += " (RAM only; Preferences unavailable, resets on reboot)";
      else if (!persisted) message += " (applied now, but saving to Preferences failed)";
      server.send(200, "text/plain", message);
      return;
    } else if (action == "txfrequency") {
      if (!server.hasArg("value")) { server.send(400, "text/plain", "Missing TX frequency value"); return; }
      long parsed = server.arg("value").toInt();
      if (parsed < TX_FREQUENCY_MIN_HZ || parsed > TX_FREQUENCY_MAX_HZ) {
        server.send(400, "text/plain", "TX frequency setting must be between 1000 and 12000 Hz");
        return;
      }
      uint16_t value = (uint16_t)parsed;
      targetTxFrequencies[previewIndex] = value;
      char prefKey[8];
      snprintf(prefKey, sizeof(prefKey), "tx%u", (unsigned)previewIndex);
      bool persisted = prefsReady && prefs.putUShort(prefKey, value) > 0;
      String message = String("TX frequency setting for ") + targets[previewIndex].name + " stored as " + String(value) + " Hz (configuration only; no TX output generated)";
      if (!prefsReady) message += " (RAM only; Preferences unavailable, resets on reboot)";
      else if (!persisted) message += " (applied now, but saving to Preferences failed)";
      server.send(200, "text/plain", message);
      return;
    } else if (action == "frequency") {
      if (!server.hasArg("value")) { server.send(400, "text/plain", "Missing frequency value"); return; }
      long parsed = server.arg("value").toInt();
      if (parsed < FREQUENCY_MIN_HZ || parsed > FREQUENCY_MAX_HZ) {
        server.send(400, "text/plain", "Frequency must be between 100 and 3000 Hz");
        return;
      }
      uint16_t value = (uint16_t)parsed;
      targetFrequencies[previewIndex] = value;
      char prefKey[8];
      snprintf(prefKey, sizeof(prefKey), "fq%u", (unsigned)previewIndex);
      bool persisted = prefsReady && prefs.putUShort(prefKey, value) > 0;
      if (previewIndex == selectedIndex && detectionActive) alertToneOn = false;
      String message = String("Beep frequency for ") + targets[previewIndex].name + " set to " + String(value) + " Hz";
      if (!prefsReady) message += " (RAM only; Preferences unavailable, resets on reboot)";
      else if (!persisted) message += " (applied now, but saving to Preferences failed)";
      server.send(200, "text/plain", message);
      return;
    } else { server.send(400, "text/plain", "Unknown action"); return; }
    server.send(200, "text/plain", "OK");
  });

  // Serve dashboard directly on unknown captive URLs (avoids redirect loops)
  server.onNotFound(serveDashboardPage);

  server.begin();
  dashboardRunning = true;
  Serial.println("HTTP dashboard server started on port 80");

  if (routerSsid.length() != 0) beginRouterConnection(routerSsid, routerPassword);
  else Serial.println("AP-only mode active; open http://192.168.4.1/");
}

void setup() {
  Serial.begin(115200);
  pinMode(PIN_PREV, INPUT_PULLUP);
  pinMode(PIN_NEXT, INPUT_PULLUP);
  pinMode(PIN_OK, INPUT_PULLUP);
  pinMode(PIN_GROUND_BALANCE, INPUT_PULLUP);
  pinMode(PIN_RED, OUTPUT);
  pinMode(PIN_GREEN, OUTPUT);
  pinMode(PIN_BLUE, OUTPUT);
  pinMode(SENSOR_PIN, INPUT);
  analogReadResolution(12);
  analogSetPinAttenuation(SENSOR_PIN, ADC_11db);

  buzzerBegin();
  Wire.begin(PIN_SDA, PIN_SCL);
  Wire.setClock(100000);
  activeLcdAddress = findLcdAddress();
  if (activeLcdAddress != 0) {
    Serial.printf("I2C LCD backpack found at 0x%02X\n", activeLcdAddress);
    lcd = new LiquidCrystal_I2C(activeLcdAddress, LCD_COLS, LCD_ROWS);
    if (lcd != nullptr) {
      lcd->init();
      lcd->backlight();
      lcd->clear();
    }
  } else {
    Serial.println("No I2C LCD backpack found. Check SDA=21, SCL=22.");
  }
  quietOutputs();
  prefsReady = prefs.begin("locator", false);
  for (uint8_t i = 0; i < TARGET_COUNT; ++i) {
    char key[8];
    snprintf(key, sizeof(key), "th%u", (unsigned)i);
    uint16_t storedThreshold = prefsReady ? prefs.getUShort(key, 0) : 0;
    targetThresholds[i] = (storedThreshold >= THRESHOLD_MIN && storedThreshold <= THRESHOLD_MAX)
                            ? storedThreshold : targets[i].threshold;
    snprintf(key, sizeof(key), "fq%u", (unsigned)i);
    uint16_t storedFrequency = prefsReady ? prefs.getUShort(key, 0) : 0;
    targetFrequencies[i] = (storedFrequency >= FREQUENCY_MIN_HZ && storedFrequency <= FREQUENCY_MAX_HZ)
                             ? storedFrequency : targets[i].frequencyHz;
    snprintf(key, sizeof(key), "tx%u", (unsigned)i);
    uint16_t storedTxFrequency = prefsReady ? prefs.getUShort(key, 0) : 0;
    targetTxFrequencies[i] = (storedTxFrequency >= TX_FREQUENCY_MIN_HZ && storedTxFrequency <= TX_FREQUENCY_MAX_HZ) ? storedTxFrequency : 12000;
  }
  uint8_t saved = prefsReady ? prefs.getUChar("mode", 255) : 255;

  startDashboard();

  showWelcomeScreen();
  buzzerStart(STARTUP_BEEP_HZ);
  delay(80);
  buzzerStop();

  // Keep servicing DNS/HTTP while showing the welcome screen so the browser never times out
  uint32_t splashStart = millis();
  while (millis() - splashStart < 1200) {
    if (dashboardRunning) {
      dnsServer.processNextRequest();
      server.handleClient();
    }
    delay(5);
  }

  if (saved < TARGET_COUNT) {
    selectedIndex = saved;
    previewIndex = saved;
    hasSavedMode = true;
    writeLine(0, "Saved mode:");
    char line[LCD_COLS + 1];
    snprintf(line, sizeof(line), "%s calibrating", targets[saved].name);
    writeLine(1, line);
  } else {
    hasSavedMode = false;
    previewIndex = 0;
    showModeScreen();
  }
}

void loop() {
  uint32_t now = millis();
  if (dashboardRunning) {
    dnsServer.processNextRequest();
    server.handleClient();
  }
  pollButtons(now);
  handleButtons(now);
  takeSensorSample(now);
  updateAlert(now);
  updateButtonBeep(now);
  updateIdleBeep(now);
  maintainRouterConnection(now);
}

void sendDashboardState() {
  String json;
  json.reserve(3072);
  char color[8];
  const TargetProfile &p = targets[selectedIndex];
  snprintf(color, sizeof(color), "#%02X%02X%02X", p.r, p.g, p.b);
  bool connectedToRouter = WiFi.status() == WL_CONNECTED;
  String staIpStr = connectedToRouter ? WiFi.localIP().toString() : String("0.0.0.0");

  json = "{\"version\":\"" FW_VERSION "\",\"apIp\":\"" + WiFi.softAPIP().toString() + "\"";
  json += ",\"staConnected\":" + String(connectedToRouter ? "true" : "false");
  json += ",\"staIp\":\"" + staIpStr + "\",\"rssi\":" + String(connectedToRouter ? WiFi.RSSI() : 0);
  json += ",\"savedSsid\":\"" + escapeJson(routerSsid) + "\"";
  json += ",\"hasPassword\":" + String(routerPassword.length() > 0 ? "true" : "false");
  json += ",\"wifiMessage\":\"" + escapeJson(lastWifiMessage) + "\"";
  json += ",\"mode\":" + String(selectedIndex) + ",\"preview\":" + String(previewIndex);
  json += ",\"previewThreshold\":" + String(targetThresholds[previewIndex]);
  json += ",\"previewFrequency\":" + String(targetFrequencies[previewIndex]);
  json += ",\"previewTxFrequency\":" + String(targetTxFrequencies[previewIndex]);
  json += ",\"frequency\":" + String(targetFrequencies[selectedIndex]);
  json += ",\"name\":\"" + String(p.name) + "\",\"color\":\"" + String(color) + "\"";
  json += ",\"baseline\":" + String(baseline) + ",\"reading\":" + String(lastReading);
  json += ",\"delta\":" + String(lastDelta) + ",\"threshold\":" + String(targetThresholds[selectedIndex]);
  json += ",\"ready\":" + String(sensorReady ? "true" : "false");
  json += ",\"detect\":" + String(detectionActive ? "true" : "false") + ",\"profiles\":[";
  for (uint8_t i = 0; i < TARGET_COUNT; ++i) {
    if (i) json += ',';
    char c[8];
    snprintf(c, sizeof(c), "#%02X%02X%02X", targets[i].r, targets[i].g, targets[i].b);
    json += "{\"name\":\"" + String(targets[i].name) + "\",\"color\":\"" + String(c);
    json += "\",\"threshold\":" + String(targetThresholds[i]);
    json += ",\"frequency\":" + String(targetFrequencies[i]);
    json += ",\"txFrequency\":" + String(targetTxFrequencies[i]) + "}";
  }
  json += "],\"history\":[";
  uint8_t count = historyCount[selectedIndex];
  uint8_t start = (historyWrite[selectedIndex] + HISTORY_LENGTH - count) % HISTORY_LENGTH;
  for (uint8_t i = 0; i < count; ++i) {
    if (i) json += ',';
    json += String(signalHistory[selectedIndex][(start + i) % HISTORY_LENGTH]);
  }
  json += "]}";
  server.sendHeader("Cache-Control", "no-store");
  server.send(200, "application/json", json);
}
