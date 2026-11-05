#include <WiFi.h>
#include "WiFiProv.h"
#include <HTTPClient.h>
#include <ArduinoJson.h>
#include <time.h>
#include <Wire.h>
#include <Adafruit_ADS1X15.h>
#include <DHT.h>

HardwareSerial pmsSerial(1);

DHT dht22(4, DHT22);

Adafruit_ADS1115 ads;
const uint8_t  ADS_ADDR = 0x48;
const adsGain_t ADS_GAIN = GAIN_TWOTHIRDS;

const char* PROJECT_ID = "pollutracker-bf276";
const char* TRACKER_ID = "tracker_002";

const char* POP               = "abcd1234";
const char* SERVICE_KEY       = NULL;
bool        RESET_PROVISIONED = true;
String      SERVICE_NAME;

const char* NTP_SERVER     = "pool.ntp.org";
const long  GMT_OFFSET_SEC = 28800;
const int   DAYLIGHT_OFFSET = 0;

const unsigned long SEND_INTERVAL_MS = 5000;
unsigned long lastSendMillis = 0;

// Timestamp Handler
String getTimestamp() {
  struct tm timeinfo;
  if (!getLocalTime(&timeinfo)) return "unavailable";
  char buf[30];
  strftime(buf, sizeof(buf), "%Y-%m-%dT%H:%M:%S+08:00", &timeinfo);
  return String(buf);
}

String getDateOnly() {
  struct tm timeinfo;
  if (!getLocalTime(&timeinfo)) return "unavailable";
  char buf[12];
  strftime(buf, sizeof(buf), "%Y-%m-%d", &timeinfo);
  return String(buf);
}

String getTimeOnly() {
  struct tm timeinfo;
  if (!getLocalTime(&timeinfo)) return "unavailable";
  char buf[10];
  strftime(buf, sizeof(buf), "%H:%M:%S", &timeinfo);
  return String(buf);
}

// Provisioning Event Handler
void SysProvEvent(arduino_event_t *sys_event) {
  switch (sys_event->event_id) {
    case ARDUINO_EVENT_PROV_START:
      Serial.println("\nSearching for Application");
      Serial.print("Service name: ");
      Serial.println(SERVICE_NAME);
      break;

    case ARDUINO_EVENT_WIFI_STA_GOT_IP:
      Serial.print("\nWiFi Connected! IP address: ");
      Serial.println(IPAddress(sys_event->event_info.got_ip.ip_info.ip.addr));
      break;

    case ARDUINO_EVENT_PROV_CRED_RECV:
      Serial.println("\nReceived WiFi credentials from app:");
      Serial.print("  SSID: ");
      Serial.println((const char *)sys_event->event_info.prov_cred_recv.ssid);
      break;

    case ARDUINO_EVENT_PROV_CRED_FAIL:
      Serial.println("\nProvisioning failed!");
      if (sys_event->event_info.prov_fail_reason == WIFI_REASON_AUTH_FAIL) {
        Serial.println("  Reason: Wi-Fi password incorrect.");
      } else {
        Serial.println("  Reason: Wi-Fi AP not found or connection failed.");
      }
      break;

    case ARDUINO_EVENT_PROV_CRED_SUCCESS:
      Serial.println("\nProvisioning successful — credentials accepted.");
      break;

    case ARDUINO_EVENT_PROV_END:
      Serial.println("\nProvisioning session ended.");
      break;

    default:
      break;
  }
}

// PMS5003
const int PMS_HISTORY      = 7;
const int PMS_FIELD_OFFSET = 10;
const int PMS_MAX_VALID    = 1000;

int  pmsHistory[3][PMS_HISTORY];
int  pmsHistCount = 0;
int  pmsHistIdx   = 0;
unsigned long lastPmsFrameMs = 0;

const int PMS_PM1_0 = 0;
const int PMS_PM2_5 = 1;
const int PMS_PM10  = 2;

int  pmsValues[3] = { -1, -1, -1 };
bool pmsValid     = false;

int medianOf(const int *src, int n) {
  int tmp[PMS_HISTORY];
  for (int i = 0; i < n; i++) tmp[i] = src[i];
  for (int i = 1; i < n; i++) {
    int key = tmp[i], j = i - 1;
    while (j >= 0 && tmp[j] > key) { tmp[j + 1] = tmp[j]; j--; }
    tmp[j + 1] = key;
  }
  return tmp[n / 2];
}

void pollPMS5003() {
  static uint8_t frame[32];
  static int pos = 0;

  while (pmsSerial.available()) {
    uint8_t b = pmsSerial.read();

    if (pos == 0 && b != 0x42) continue;
    if (pos == 1 && b != 0x4D) { pos = (b == 0x42) ? 1 : 0; continue; }

    frame[pos++] = b;
    if (pos < 32) continue;
    pos = 0;

    uint16_t sum = 0;
    for (int i = 0; i < 30; i++) sum += frame[i];
    uint16_t rx  = (frame[30] << 8) | frame[31];
    uint16_t len = (frame[2]  << 8) | frame[3];
    if (sum != rx || len != 28) continue;

    int  sample[3];
    bool ok = true;
    for (int i = 0; i < 3; i++) {
      int o = PMS_FIELD_OFFSET + i * 2;
      sample[i] = (frame[o] << 8) | frame[o + 1];
      if (sample[i] > PMS_MAX_VALID) ok = false;
    }
    if (!ok) continue;

    for (int i = 0; i < 3; i++) pmsHistory[i][pmsHistIdx] = sample[i];
    pmsHistIdx = (pmsHistIdx + 1) % PMS_HISTORY;
    if (pmsHistCount < PMS_HISTORY) pmsHistCount++;

    for (int i = 0; i < 3; i++) pmsValues[i] = medianOf(pmsHistory[i], pmsHistCount);
    pmsValid       = true;
    lastPmsFrameMs = millis();
  }
}

// Time Sync
void syncTime() {
  Serial.print("Syncing time with NTP...");
  configTime(GMT_OFFSET_SEC, DAYLIGHT_OFFSET, NTP_SERVER);
  struct tm timeinfo;
  int retries = 0;
  while (!getLocalTime(&timeinfo) && retries < 10) {
    delay(1000); Serial.print("."); retries++;
  }
  Serial.println(retries < 10
    ? "\nTime synced: " + getTimestamp()
    : "\nNTP sync failed.");
}

// SendToFirebase
void sendToFirebase(int16_t mqRaw[], float mqVolts[],
                    int dhtValues[],
                    int pmsVals[], bool pmsOk) {
  HTTPClient http;
  String url = "https://firestore.googleapis.com/v1/projects/" +
               String(PROJECT_ID) +
               "/databases/(default)/documents/devices/" +
               String(TRACKER_ID) + "/readings/";

  http.begin(url);
  http.addHeader("Content-Type", "application/json");

  JsonDocument doc;
  JsonObject fields = doc["fields"].to<JsonObject>();

  fields["timestamp"]["stringValue"] = getTimestamp();
  fields["date"]["stringValue"]      = getDateOnly();
  fields["time"]["stringValue"]      = getTimeOnly();

  const char* mqRawKeys[]  = { "mq2",   "mq9",   "mq135",   "mq131"   };
  const char* mqVoltKeys[] = { "mq2_v", "mq9_v", "mq135_v", "mq131_v" };
  for (int i = 0; i < 4; i++) {
    fields[mqRawKeys[i]]["integerValue"]  = String(mqRaw[i]);
    fields[mqVoltKeys[i]]["doubleValue"]  = mqVolts[i];
  }

  fields["temperature"]["integerValue"] = String(dhtValues[0]);
  fields["humidity"]["integerValue"]    = String(dhtValues[1]);

  const char* pmsKeys[] = { "pm1_0", "pm2_5", "pm10" };
  for (int i = 0; i < 3; i++) {
    if (pmsOk) fields[pmsKeys[i]]["integerValue"] = String(pmsVals[i]);
    else       fields[pmsKeys[i]]["nullValue"]    = nullptr;
  }

  String body;
  serializeJson(doc, body);

  Serial.println("\nSending to Firebase.");
  Serial.println(body);

  int httpCode = http.POST(body);
  Serial.print("HTTP Code: ");
  Serial.println(httpCode);
  if (httpCode > 0) Serial.println("Response: " + http.getString());
  else              Serial.println("No Data Sent");

  http.end();
}

void setup() {
  pmsSerial.setRxBufferSize(1024);
  Serial.begin(115200);
  pmsSerial.begin(9600, SERIAL_8N1, 16, 17);

  dht22.begin();

  Serial.println("Preparing PMS5003...");
  delay(30000);

  Wire.begin();
  if (!ads.begin(ADS_ADDR)) {
    Serial.println("Failed to initialize ADS1115. Check wiring/address.");
  }
  ads.setGain(ADS_GAIN);

  while (pmsSerial.available()) pmsSerial.read();
  pmsHistCount = 0;
  pmsHistIdx   = 0;
  pmsValid     = false;

  SERVICE_NAME = "PROV_" + String(TRACKER_ID);

  WiFi.onEvent(SysProvEvent);

  WiFiProv.beginProvision(
    NETWORK_PROV_SCHEME_BLE,
    NETWORK_PROV_SCHEME_HANDLER_FREE_BTDM,
    NETWORK_PROV_SECURITY_1,
    POP,
    SERVICE_NAME.c_str(),
    SERVICE_KEY,
    NULL,
    RESET_PROVISIONED
  );

  syncTime();
}


void loop() {
  pollPMS5003();        
  unsigned long now = millis();

  static unsigned long lastCountdownMillis = 0;
  if (now - lastCountdownMillis >= 1000) {
    lastCountdownMillis = now;

    unsigned long msRemaining  = SEND_INTERVAL_MS - (now - lastSendMillis);
    unsigned long minRemaining = msRemaining / 60000;
    unsigned long secRemaining = (msRemaining % 60000) / 1000;

    Serial.print("Next send in: ");
    Serial.print(minRemaining);
    Serial.print("m ");
    Serial.print(secRemaining);
    Serial.println("s");
  }

  if (now - lastSendMillis >= SEND_INTERVAL_MS) {
    lastSendMillis = now;

    if (now - lastPmsFrameMs > 5000) pmsValid = false;

      if (pmsValid) {
      Serial.print("PM1.0: "); Serial.println(pmsValues[PMS_PM1_0]);
      Serial.print("PM2.5: "); Serial.println(pmsValues[PMS_PM2_5]);
      Serial.print("PM10:  "); Serial.println(pmsValues[PMS_PM10]);
    } else {
      Serial.println("PMS5003: no fresh frame (check wiring/power)");
    }

    int16_t mqRaw[4];
    mqRaw[0] = ads.readADC_SingleEnded(0);
    mqRaw[1] = ads.readADC_SingleEnded(1);
    mqRaw[2] = ads.readADC_SingleEnded(2);
    mqRaw[3] = ads.readADC_SingleEnded(3);

 
    float mqVolts[4];
    for (int i = 0; i < 4; i++) {
      mqVolts[i] = ads.computeVolts(mqRaw[i]);
    }

    const float MQ_SUPPLY_VOLTAGE = 5.0f;
    const float SCALE_MIN         = 100.0f;
    const float SCALE_MAX         = 800.0f;

    for (int i = 0; i < 4; i++) {
      float normalized = constrain(mqVolts[i] / MQ_SUPPLY_VOLTAGE, 0.0f, 1.0f);
      mqRaw[i]         = (int16_t)(normalized * (SCALE_MAX - SCALE_MIN) + SCALE_MIN);
    }

    // DHT22
    int dhtValues[2] = { 0, 0 };
    float temp = dht22.readTemperature();
    float hum  = dht22.readHumidity();

    if (isnan(temp) || isnan(hum)) {
      Serial.println("Failed to read from DHT22.");
      return;
    }

    dhtValues[0] = (int)temp;
    dhtValues[1] = (int)hum;

    Serial.println("Timestamp: " + getTimestamp());
    Serial.println(pmsValid ? "PMS5003 VALID" : "PMS5003 NOT READY");

    sendToFirebase(mqRaw, mqVolts, dhtValues, pmsValues, pmsValid);
  }
}
