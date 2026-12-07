# Standalone ESP32 pet feeder

The Flutter app controls the ESP32 directly over Bluetooth Low Energy (BLE),
with optional local Wi-Fi as a fallback. No cloud account or internet
connection is required. BLE is available even when Wi-Fi is not.

## Configure and upload the firmware

1. Open `esp32_pet_feeder/esp32_pet_feeder.ino` in Arduino IDE.
2. Select the ESP32-WROOM board and install the ESP32 board package plus the
   `ArduinoJson` and `NimBLE-Arduino` libraries.
3. Set `DEVICE_ID` to the same ID entered in the app. Use 1–16 letters,
   numbers, underscores, or hyphens.
4. For automatic or Wi-Fi-only operation, set `WIFI_SSID`, `WIFI_PASSWORD`,
   and a unique `LOCAL_DEVICE_KEY` of at least 16 characters. The shared key
   protects the optional local HTTP API. BLE-only mode does not need Wi-Fi
   credentials or a local key.
5. Configure actual relay and sensor GPIOs and calibrate sensor ADC values.
6. Upload the sketch and open Arduino IDE's Serial Monitor at 115200 baud.
   When Wi-Fi connects, copy the printed ESP32 local address into the app.
7. In app settings, select **Bluetooth BLE only**, **Local Wi-Fi only**, or
   **Automatic: BLE first, Wi-Fi fallback**. Automatic mode requires the local
   address and shared key as a fallback.

The app scans for the BLE name `Feeder-<DEVICE_ID>` and service UUID
`e49e1f70-18a0-4b54-a931-0e426fcf7100`. Its control characteristic UUID is
`e49e1f71-18a0-4b54-a931-0e426fcf7100`.

The characteristic uses compact commands `Q` (request state), `F1`/`F0`
(food on/off), `W1`/`W0` (water on/off), and `T<HH:MM>` (set a daily food
schedule, in 24-hour time); `T-` clears the schedule. State notifications use
`S,<foodLevel>,<waterLevel>,<foodOn>,<waterOn>,<feedingTimeHHMM>,<clockSynced>`.
The BLE state schedule field omits the colon to fit within the default BLE
notification payload size.

The schedule is saved in ESP32 nonvolatile storage and runs on the device even
when the app is closed. The ESP32 must have Wi-Fi with internet access so it
can synchronize its clock using NTP. Schedule times use Philippine time
(UTC+8). The firmware dispenses once per day at the configured time; the
existing five-second actuator timeout still applies. BLE-only app control does
not remove this Wi-Fi requirement for accurate scheduling.

## Connection and safety notes

BLE control is unauthenticated in this starter firmware. Only use it in a
trusted environment; anyone nearby who can connect to the feeder may operate
its configured outputs. Local Wi-Fi control is limited to the trusted LAN by
the shared key. Do not port-forward the ESP32's HTTP port or expose it to the
public internet.

Outputs are disabled while their GPIO is `-1`. Only connect an ESP32 output to
a properly rated relay or motor driver, never directly to a motor or pump.
Confirm relay polarity and wiring before enabling it. An enabled actuator
automatically stops after five seconds as a starter fail-safe; test the
physical mechanism safely before use.

Sensors are generic analog placeholders; set the pins and calibrate empty/full
readings for the real sensors. Wi-Fi setup is nonblocking, so BLE remains
available if the router is unavailable. The camera URL field is reserved for
future hardware; live preview requires matching the actual camera's stream
protocol.
