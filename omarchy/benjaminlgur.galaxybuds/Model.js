.pragma library

// Pure helpers for the Galaxy Buds bar widget. Everything that comes from
// GalaxyBudsClient (its settings file, its D-Bus replies) is treated as
// untrusted: parsed defensively, bounded, and never interpolated into a shell.

var SERVICE = "me.timschneeberger.GalaxyBudsClient"
var DEVICE_PATH = "/me/timschneeberger/galaxybudsclient/device"
var DEVICE_IFACE = "me.timschneeberger.GalaxyBudsClient.Device"
var APP_PATH = "/me/timschneeberger/galaxybudsclient"
var APP_IFACE = "me.timschneeberger.GalaxyBudsClient.Application"

// Display order for the noise control chips; the device decides which appear.
var NOISE_MODES = ["Off", "AmbientSound", "Adaptive", "NoiseReduction"]

var MAX_TEXT = 64

function normalizeMac(value) {
  var mac = String(value || "").trim().toUpperCase()
  return /^([0-9A-F]{2}:){5}[0-9A-F]{2}$/.test(mac) ? mac : ""
}

// The MAC addresses of the earbuds registered in GalaxyBudsClient's
// settings.json, so the widget only appears for buds the app manages.
function registeredMacs(settingsText) {
  var data
  try {
    data = JSON.parse(String(settingsText || ""))
  } catch (e) {
    return []
  }
  var macs = []
  var devices = data && Array.isArray(data.Devices) ? data.Devices : []
  for (var i = 0; i < devices.length && i < 16; i++) {
    var mac = normalizeMac(devices[i] && devices[i].MacAddress)
    if (mac && macs.indexOf(mac) < 0) macs.push(mac)
  }
  var last = normalizeMac(data && data.LastDeviceMac)
  if (last && macs.indexOf(last) < 0) macs.push(last)
  return macs
}

function cleanText(value, maxLength) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\u0000-\u001f\u007f]/g, " ")
    .trim()
    .slice(0, maxLength || MAX_TEXT)
}

// The buds only take noise control changes while at least one is worn.
function anyWorn(device) {
  return !!device && (device.wearLeft === "Wearing" || device.wearRight === "Wearing")
}

function cleanInt(value, min, max, fallback) {
  var n = Number(value)
  if (!isFinite(n)) return fallback
  n = Math.round(n)
  return n < min || n > max ? fallback : n
}

// busctl --json=short prints a{sv} as {"type":"a{sv}","data":[{key:{type,data}}]}.
function parseDevice(jsonText) {
  var reply
  try {
    reply = JSON.parse(String(jsonText || "").trim())
  } catch (e) {
    return null
  }
  var props = reply && Array.isArray(reply.data) ? reply.data[0] : null
  if (!props || typeof props !== "object") return null

  function raw(key) {
    var entry = props[key]
    return entry && typeof entry === "object" ? entry.data : undefined
  }

  var supported = []
  var modes = raw("SupportedNoiseControlModes")
  if (Array.isArray(modes)) {
    for (var i = 0; i < NOISE_MODES.length; i++)
      if (modes.indexOf(NOISE_MODES[i]) >= 0) supported.push(NOISE_MODES[i])
  }

  var noiseMode = cleanText(raw("NoiseControlMode"))
  if (NOISE_MODES.indexOf(noiseMode) < 0) noiseMode = ""

  var ambientMax = cleanInt(raw("AmbientSoundVolumeMax"), -1, 10, -1)

  return {
    name: cleanText(raw("Name")),
    model: cleanText(raw("Model")),
    batteryLeft: cleanInt(raw("BatteryLeft"), -1, 100, -1),
    batteryRight: cleanInt(raw("BatteryRight"), -1, 100, -1),
    // The buds report the case at 0 while they're out of it; a truly empty
    // case can't report at all, so 0 means unknown.
    batteryCase: cleanInt(raw("BatteryCase"), 1, 100, -1),
    wearLeft: cleanText(raw("WearStateLeft")),
    wearRight: cleanText(raw("WearStateRight")),
    noiseMode: noiseMode,
    supportedModes: supported,
    ambientVolume: cleanInt(raw("AmbientSoundVolume"), -1, ambientMax < 0 ? -1 : ambientMax, -1),
    ambientMax: ambientMax
  }
}

// What a failed GetAll means: the app isn't on the bus at all ("stopped"), or
// it is but has no device object yet because it hasn't reached the buds.
function failureState(stderrText) {
  var text = String(stderrText || "")
  if (/not activatable|not provided by any|ServiceUnknown|NameHasNoOwner|name .* was not found/i.test(text))
    return "stopped"
  return "connecting"
}

// The lower of the two earbuds, the number that decides when to charge.
function lowestBud(device) {
  if (!device) return -1
  var levels = [device.batteryLeft, device.batteryRight].filter(function(v) { return v >= 0 })
  return levels.length ? Math.min.apply(null, levels) : -1
}

// GalaxyBudsClient's PlacementStates, as the i18n key that describes each.
function wearKey(wearState) {
  switch (wearState) {
  case "Wearing": return "wear.inEar"
  case "Idle": return "wear.outOfEar"
  case "Case":
  case "ClosedCase": return "wear.inCase"
  case "Charging": return "wear.charging"
  default: return "wear.unknown"
  }
}

function nextMode(supported, current, delta) {
  if (!supported || supported.length === 0) return ""
  var i = supported.indexOf(current)
  if (i < 0) return supported[0]
  return supported[Math.max(0, Math.min(supported.length - 1, i + delta))]
}

function cycleMode(supported, current) {
  if (!supported || supported.length === 0) return ""
  var i = supported.indexOf(current)
  return supported[(i + 1) % supported.length]
}
