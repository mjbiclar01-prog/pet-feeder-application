/*
  Standalone pet feeder firmware for ESP32-WROOM.

  BLE works without Wi-Fi. The optional local REST API is available only on
  the configured private Wi-Fi network.

  Configure placeholders and verify sensor/relay wiring before connecting
  actuators. Outputs remain disabled while their GPIO is -1.
*/

#include <Arduino.h>
#include <ArduinoJson.h>
#include <NimBLEDevice.h>
#include <Preferences.h>
#include <WebServer.h>
#include <WiFi.h>
#include <cstring>
#include <math.h>
#include <string>
#include <time.h>

const char WIFI_SSID[] = "REPLACE_WITH_WIFI_NAME";
const char WIFI_PASSWORD[] = "REPLACE_WITH_WIFI_PASSWORD";
const char DEVICE_ID[] = "pet-feeder-1";
const char LOCAL_DEVICE_KEY[] = "REPLACE_WITH_RANDOM_KEY_AT_LEAST_16_CHARS";

// Connect relays or motor drivers here, not motors or pumps directly.
constexpr int FOOD_RELAY_PIN = -1;
constexpr int WATER_RELAY_PIN = -1;
constexpr bool RELAY_ACTIVE_LOW = true;
constexpr unsigned long MAX_ACTUATOR_ON_MS = 5000;

// Set these to the installed analog sensor pins, then calibrate readings.
constexpr int FOOD_LEVEL_SENSOR_PIN = -1;
constexpr int WATER_LEVEL_SENSOR_PIN = -1;
constexpr int FOOD_EMPTY_ADC = 0;
constexpr int FOOD_FULL_ADC = 4095;
constexpr int WATER_EMPTY_ADC = 0;
constexpr int WATER_FULL_ADC = 4095;

constexpr unsigned long SENSOR_UPDATE_INTERVAL_MS = 2000;
constexpr unsigned long WIFI_RETRY_INTERVAL_MS = 10000;
constexpr char BLE_SERVICE_UUID[] = "e49e1f70-18a0-4b54-a931-0e426fcf7100";
constexpr char BLE_CONTROL_UUID[] = "e49e1f71-18a0-4b54-a931-0e426fcf7100";

WebServer localServer(80);
NimBLECharacteristic *bleControlCharacteristic = nullptr;
Preferences feederPreferences;

String feedingTime;
String lastScheduledDate;
String cameraStreamUrl;
bool localApiStarted = false;
bool wifiAttempted = false;
bool clockSyncRequested = false;
bool foodOutputOn = false;
bool waterOutputOn = false;
unsigned long foodStartedAt = 0;
unsigned long waterStartedAt = 0;
unsigned long lastSensorUpdateAt = 0;
unsigned long lastWifiAttemptAt = 0;

bool clockIsSynced() {
  return time(nullptr) > 1700000000;
}

void setRelay(int pin, bool enabled) {
  if (pin < 0) return;
  const int onLevel = RELAY_ACTIVE_LOW ? LOW : HIGH;
  digitalWrite(pin, enabled ? onLevel : !onLevel);
}

void setFoodOutput(bool enabled) {
  setRelay(FOOD_RELAY_PIN, enabled);
  foodOutputOn = enabled && FOOD_RELAY_PIN >= 0;
  if (foodOutputOn) foodStartedAt = millis();
}

void setWaterOutput(bool enabled) {
  setRelay(WATER_RELAY_PIN, enabled);
  waterOutputOn = enabled && WATER_RELAY_PIN >= 0;
  if (waterOutputOn) waterStartedAt = millis();
}

int readLevelPercent(int pin, int emptyAdc, int fullAdc) {
  if (pin < 0 || emptyAdc == fullAdc) return 0;
  const int reading = analogRead(pin);
  const float percent =
      (static_cast<float>(reading - emptyAdc) * 100.0f) /
      static_cast<float>(fullAdc - emptyAdc);
  return constrain(static_cast<int>(lroundf(percent)), 0, 100);
}

void publishBleState() {
  if (bleControlCharacteristic == nullptr) return;
  const String bleFeedingTime = feedingTime.isEmpty()
                                    ? ""
                                    : feedingTime.substring(0, 2) +
                                          feedingTime.substring(3, 5);
  const String state =
      String("S,") +
      readLevelPercent(FOOD_LEVEL_SENSOR_PIN, FOOD_EMPTY_ADC, FOOD_FULL_ADC) +
      "," +
      readLevelPercent(WATER_LEVEL_SENSOR_PIN, WATER_EMPTY_ADC, WATER_FULL_ADC) +
      "," + (foodOutputOn ? "1" : "0") + "," +
      (waterOutputOn ? "1" : "0") + "," + bleFeedingTime + "," +
      (clockIsSynced() ? "1" : "0");
  bleControlCharacteristic->setValue(state.c_str());
  bleControlCharacteristic->notify();
}

bool validDeviceKey() {
  return localServer.header("X-Device-Key") == LOCAL_DEVICE_KEY &&
         strlen(LOCAL_DEVICE_KEY) >= 16 &&
         strncmp(LOCAL_DEVICE_KEY, "REPLACE_", 8) != 0;
}

void buildState(JsonDocument &state) {
  state["online"] = true;
  state["foodLevel"] =
      readLevelPercent(FOOD_LEVEL_SENSOR_PIN, FOOD_EMPTY_ADC, FOOD_FULL_ADC);
  state["waterLevel"] =
      readLevelPercent(WATER_LEVEL_SENSOR_PIN, WATER_EMPTY_ADC, WATER_FULL_ADC);
  state["foodDispensing"] = foodOutputOn;
  state["waterDispensing"] = waterOutputOn;
  state["feedingTime"] = feedingTime;
  state["clockSynced"] = clockIsSynced();
  state["cameraConfigured"] = !cameraStreamUrl.isEmpty();
}

void sendLocalState() {
  if (!validDeviceKey()) {
    localServer.send(401, "application/json", "{\"error\":\"unauthorized\"}");
    return;
  }
  JsonDocument state;
  buildState(state);
  String body;
  serializeJson(state, body);
  localServer.send(200, "application/json", body);
}

bool applyFeedingTime(const String &requestedTime) {
  if (!requestedTime.isEmpty()) {
    if (requestedTime.length() != 5 || requestedTime.charAt(2) != ':') {
      return false;
    }
    for (unsigned int i = 0; i < requestedTime.length(); i++) {
      if (i == 2) continue;
      if (!isDigit(requestedTime.charAt(i))) return false;
    }
    const int hour = requestedTime.substring(0, 2).toInt();
    const int minute = requestedTime.substring(3, 5).toInt();
    if (hour > 23 || minute > 59) return false;
  }
  feedingTime = requestedTime;
  feederPreferences.putString("feedTime", feedingTime);
  return true;
}

bool applyLocalCommand(const String &action, JsonVariantConst value) {
  if (action == "food" && value.is<bool>()) {
    setFoodOutput(value.as<bool>());
  } else if (action == "water" && value.is<bool>()) {
    setWaterOutput(value.as<bool>());
  } else if (action == "feedingTime" && value.is<const char *>()) {
    if (!applyFeedingTime(value.as<String>())) return false;
  } else if (action == "cameraUrl" && value.is<const char *>()) {
    cameraStreamUrl = value.as<String>();
  } else {
    return false;
  }

  publishBleState();
  return true;
}

void handleLocalCommand() {
  if (!validDeviceKey()) {
    localServer.send(401, "application/json", "{\"error\":\"unauthorized\"}");
    return;
  }
  JsonDocument command;
  const DeserializationError error =
      deserializeJson(command, localServer.arg("plain"));
  if (error || !command["action"].is<const char *>() ||
      command["value"].isNull()) {
    localServer.send(400, "application/json", "{\"error\":\"invalid command\"}");
    return;
  }
  if (!applyLocalCommand(command["action"].as<String>(), command["value"])) {
    localServer.send(400, "application/json", "{\"error\":\"unsupported command\"}");
    return;
  }
  localServer.send(200, "application/json", "{\"ok\":true}");
}

class FeederCharacteristicCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic *characteristic, NimBLEAttValue &value,
               NimBLEConnInfo &connInfo) override {
    const std::string command(value.c_str(), value.length());
    if (command == "Q") {
      publishBleState();
    } else if (command == "F1" || command == "F0") {
      setFoodOutput(command == "F1");
      publishBleState();
    } else if (command == "W1" || command == "W0") {
      setWaterOutput(command == "W1");
      publishBleState();
    } else if (command == "T-") {
      applyFeedingTime("");
      publishBleState();
    } else if (command.length() == 6 && command[0] == 'T') {
      applyFeedingTime(String(command.substr(1).c_str()));
      publishBleState();
    }
  }
};

class FeederServerCallbacks : public NimBLEServerCallbacks {
  void onDisconnect(NimBLEServer *server, NimBLEConnInfo &connInfo,
                    int reason) override {
    NimBLEDevice::startAdvertising();
  }
};

FeederCharacteristicCallbacks characteristicCallbacks;
FeederServerCallbacks serverCallbacks;

void configureBle() {
  const String deviceName = String("Feeder-") + DEVICE_ID;
  NimBLEDevice::init(deviceName.c_str());
  NimBLEServer *server = NimBLEDevice::createServer();
  server->setCallbacks(&serverCallbacks);

  NimBLEService *service = server->createService(BLE_SERVICE_UUID);
  bleControlCharacteristic = service->createCharacteristic(
      BLE_CONTROL_UUID,
      NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::WRITE |
          NIMBLE_PROPERTY::NOTIFY);
  bleControlCharacteristic->setCallbacks(characteristicCallbacks);
  bleControlCharacteristic->setValue("S,0,0,0,0");
  service->start();

  NimBLEAdvertising *advertising = NimBLEDevice::getAdvertising();
  advertising->addServiceUUID(BLE_SERVICE_UUID);
  advertising->setName(deviceName.c_str());
  advertising->start();
}

void configureLocalApi() {
  const char *requestHeaders[] = {"X-Device-Key"};
  localServer.collectHeaders(requestHeaders, 1);
  localServer.on("/api/state", HTTP_GET, sendLocalState);
  localServer.on("/api/command", HTTP_POST, handleLocalCommand);
  localServer.onNotFound([]() {
    localServer.send(404, "application/json", "{\"error\":\"not found\"}");
  });
  localServer.begin();
  localApiStarted = true;
  Serial.print("ESP32 local address: http://");
  Serial.println(WiFi.localIP());
}

void connectWifiIfReady() {
  if (strncmp(WIFI_SSID, "REPLACE_", 8) == 0 ||
      WiFi.status() == WL_CONNECTED) {
    return;
  }
  if (wifiAttempted &&
      millis() - lastWifiAttemptAt < WIFI_RETRY_INTERVAL_MS) {
    return;
  }
  wifiAttempted = true;
  lastWifiAttemptAt = millis();
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
  Serial.println("Trying configured Wi-Fi; BLE remains available.");
}

void synchronizeClockIfConnected() {
  if (WiFi.status() != WL_CONNECTED || clockSyncRequested) return;
  configTzTime("PHT-8", "pool.ntp.org", "time.nist.gov");
  clockSyncRequested = true;
  Serial.println("Synchronizing the feeder clock using Philippine time.");
}

void runFeedingSchedule() {
  if (feedingTime.length() != 5 || !clockIsSynced()) return;

  tm localTime;
  if (!getLocalTime(&localTime, 0)) return;
  char scheduledDate[9];
  snprintf(scheduledDate, sizeof(scheduledDate), "%04d%02d%02d",
           localTime.tm_year + 1900, localTime.tm_mon + 1, localTime.tm_mday);
  if (localTime.tm_hour != feedingTime.substring(0, 2).toInt() ||
      localTime.tm_min != feedingTime.substring(3, 5).toInt() ||
      lastScheduledDate == scheduledDate) {
    return;
  }

  setFoodOutput(true);
  lastScheduledDate = scheduledDate;
  feederPreferences.putString("lastFeedDate", lastScheduledDate);
  publishBleState();
  Serial.println("Scheduled food dispensing started.");
}

void stopOutputsAfterTimeout() {
  const unsigned long now = millis();
  bool changed = false;
  if (foodOutputOn && now - foodStartedAt >= MAX_ACTUATOR_ON_MS) {
    setFoodOutput(false);
    changed = true;
  }
  if (waterOutputOn && now - waterStartedAt >= MAX_ACTUATOR_ON_MS) {
    setWaterOutput(false);
    changed = true;
  }
  if (changed) publishBleState();
}

void setup() {
  Serial.begin(115200);
  analogReadResolution(12);
  feederPreferences.begin("pet-feeder", false);
  feedingTime = feederPreferences.getString("feedTime", "");
  lastScheduledDate = feederPreferences.getString("lastFeedDate", "");

  if (FOOD_RELAY_PIN >= 0) {
    pinMode(FOOD_RELAY_PIN, OUTPUT);
    setFoodOutput(false);
  }
  if (WATER_RELAY_PIN >= 0) {
    pinMode(WATER_RELAY_PIN, OUTPUT);
    setWaterOutput(false);
  }
  if (FOOD_LEVEL_SENSOR_PIN >= 0) pinMode(FOOD_LEVEL_SENSOR_PIN, INPUT);
  if (WATER_LEVEL_SENSOR_PIN >= 0) pinMode(WATER_LEVEL_SENSOR_PIN, INPUT);

  configureBle();
  Serial.println("BLE feeder ready.");

  WiFi.mode(WIFI_STA);
  connectWifiIfReady();
}

void loop() {
  connectWifiIfReady();
  synchronizeClockIfConnected();
  if (WiFi.status() == WL_CONNECTED && !localApiStarted) {
    configureLocalApi();
  }
  if (localApiStarted) localServer.handleClient();
  runFeedingSchedule();
  stopOutputsAfterTimeout();

  if (millis() - lastSensorUpdateAt >= SENSOR_UPDATE_INTERVAL_MS) {
    lastSensorUpdateAt = millis();
    publishBleState();
  }
}
