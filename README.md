# POC BLE – ESP32-S3 ↔ Flutter

Prova de conceito de comunicação BLE robusta entre um **ESP32-S3** e um app **Flutter** (Android/iOS). O sistema permite monitorar o estado do hardware em tempo real, enviar comandos e receber logs diretamente pelo celular via Bluetooth Low Energy.

---

## 📡 Visão Geral da Arquitetura

```
┌─────────────────────────────────┐      BLE GATT        ┌───────────────────────┐
│          ESP32-S3               │◄──────────────────►  │    App Flutter        │
│                                 │                      │                       │
│  ┌──────────┐  ┌─────────────┐  │  Char F089 (Write)   │  ┌─────────────────┐  │
│  │  BLE GATT│  │  WiFi Stack │  │◄─────────────────────│  │ BleChunkProtocol│  │
│  │  Server  │  │  (STA Mode) │  │                      │  │   (Chunked TX)  │  │
│  └──────────┘  └─────────────┘  │  Char F090 (Notify)  │  └─────────────────┘  │
│                                 │─────────────────────►│                       │
│  ┌──────────┐  ┌─────────────┐  │  Char F091 (Notify)  │  ┌─────────────────┐  │
│  │  LED RGB │  │  BLE Scanner│  │─────────────────────►│  │   Home Screen   │  │
│  │  (NeoP.) │  │  (5s scan)  │  │                      │  │  (Dark UI)      │  │
│  └──────────┘  └─────────────┘  │                      │  └─────────────────┘  │
└─────────────────────────────────┘                      └───────────────────────┘
```

---

## 🔧 Hardware

| Componente       | Especificação                     |
| ---------------- | --------------------------------- |
| Microcontrolador | **ESP32-S3** (any DevKit)         |
| LED RGB          | WS2812B (NeoPixel) no pino **21** |
| Comunicação      | BLE 4.0+ via stack NimBLE         |

---

## 📁 Estrutura do Repositório

```
poc-ble/
├── esp32-s3/
│   └── esp32-s3.ino          # Firmware completo do microcontrolador
│
└── app_ble/
    ├── lib/
    │   ├── main.dart          # Entry point do Flutter
    │   ├── core/
    │   │   └── ble/
    │   │       ├── ble_service.dart                # Contrato (interface) do serviço BLE
    │   │       ├── flutter_reactive_ble_service.dart  # Implementação com flutter_reactive_ble
    │   │       └── ble_chunk_protocol.dart         # Protocolo de chunking e CRC32
    │   └── screens/
    │       └── home_screen.dart                    # UI principal (Dark Mode)
    └── pubspec.yaml
```

---

## ⚙️ Protocolo de Comunicação

A maior complexidade do projeto está na camada de transporte. Como payloads JSON podem ultrapassar o limite de MTU do Bluetooth (tipicamente 23–512 bytes), foi implementado um **protocolo binário de fragmentação de mensagens**.

### Estrutura do Pacote (Chunk)

| Byte(s) | Campo          | Tamanho | Descrição                                     |
| ------- | -------------- | ------- | --------------------------------------------- |
| 0       | `msg_id`       | 1 byte  | Identificador da mensagem (ex: `88` = status) |
| 1–2     | `chunk_idx`    | 2 bytes | Índice deste fragmento (little-endian)        |
| 3–4     | `total_chunks` | 2 bytes | Total de fragmentos da mensagem               |
| 5–8     | `total_len`    | 4 bytes | Tamanho total do payload + CRC em bytes       |
| 9+      | `payload`      | N bytes | Dados (JSON) + CRC32 nos últimos 4 bytes      |

### Características

- **CRC32** embutido nos últimos 4 bytes do último chunk para validação de integridade.
- O Flutter usa o campo `total_len` para descartar padding de bytes inserido pelo sistema operacional (Android/iOS), evitando erros de decodificação UTF-8.
- MTU negociado dinamicamente na conexão (até 512 bytes).

### Características GATT

| UUID (curto) | Propriedade       | Direção     | Uso                             |
| ------------ | ----------------- | ----------- | ------------------------------- |
| `F089`       | `WRITE`           | App → ESP32 | Comandos JSON                   |
| `F090`       | `NOTIFY` / `READ` | ESP32 → App | Status do sistema (1s)          |
| `F091`       | `NOTIFY` / `READ` | ESP32 → App | Histórico de comandos recebidos |

---

## 💡 Feedback Visual (LED RGB)

| Cor       | Significado                                          |
| --------- | ---------------------------------------------------- |
| 🟣 Roxo   | Idle — aguardando conexão **ou** conectado ocioso    |
| 🟢 Verde  | Conectado — pisca verde por 3s após nova conexão BLE |
| ⚪ Branco | Processando — ativo por 500ms ao receber um comando  |
| 🔴🟢🔵    | Blink colorido — ao receber comando `BLINK` do app   |

---

## 📲 Comandos Suportados (via F089)

Todos os comandos são JSON e enviados pelo protocolo de chunking.

```json
// Scanear redes WiFi
{ "cmd": "WIFI_SCAN" }

// Conectar a uma rede WiFi
{ "cmd": "WIFI_CONFIG", "ssid": "MinhaRede", "pass": "senha123" }

// Scanear dispositivos BLE próximos
{ "cmd": "BLE_SCAN" }

// Solicitar histórico de logs (envia via F091)
{ "cmd": "GET_LOGS" }

// Acionar o LED RGB em uma cor
{ "cmd": "BLINK", "color": "RED", "count": 3 }
{ "cmd": "BLINK", "color": "GREEN", "count": 2 }
{ "cmd": "BLINK", "color": "BLUE", "count": 1 }
```

---

## 🛠️ Stack Tecnológica

### Firmware (ESP32-S3)

| Tecnologia        | Uso                                 |
| ----------------- | ----------------------------------- |
| Arduino Framework | Runtime e HAL do ESP32              |
| `BLEDevice.h`     | Servidor GATT / Advertising         |
| `WiFi.h`          | Scan e conexão WiFi (modo STA)      |
| `ArduinoJson`     | Serialização/deserialização de JSON |
| `neopixelWrite()` | Controle do LED RGB WS2812          |

### App Flutter

| Tecnologia              | Uso                                   |
| ----------------------- | ------------------------------------- |
| `flutter_reactive_ble`  | Abstração BLE (scan, connect, notify) |
| `dart:convert`          | Decodificação JSON e UTF-8            |
| Material 3 / Dark Theme | Interface do usuário                  |

---

## 🚀 Como Rodar

### 1. Firmware (ESP32-S3)

**Pré-requisitos:**

- [Arduino IDE](https://www.arduino.cc/en/software) (≥ 2.x) ou VS Code com extensão Arduino
- Pacote de placas: `esp32` by Espressif (≥ 3.x) via Gerenciador de Placas
- Biblioteca: `ArduinoJson` (≥ 6.x) via Gerenciador de Bibliotecas

**Passos:**

1. Abra `esp32-s3/esp32-s3.ino` na Arduino IDE.
2. Selecione a placa `ESP32S3 Dev Module` e a porta correta.
3. Clique em **Upload**.
4. Abra o **Monitor Serial** em `115200 baud` para ver os logs.

---

### 2. App Flutter

**Pré-requisitos:**

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (≥ 3.x)
- Android SDK ou Xcode (para iOS)

**Permissões Android** (`AndroidManifest.xml` já configurado):

- `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `ACCESS_FINE_LOCATION`

**Passos:**

```bash
# Entre na pasta do app
cd app_ble

# Instale as dependências
flutter pub get

# Rode no dispositivo conectado
flutter run
```

---

## 🔄 Fluxo de Uso

```
1. Ligar ESP32  →  LED fica ROXO (aguardando)
2. Abrir o App  →  Pressionar "PROCURAR DISPOSITIVOS"
3. Selecionar "ESP32S3" na lista  →  Pressionar "CONECTAR"
4. LED fica VERDE por 3s, depois volta para ROXO
5. O app começa a receber o status (F090) a cada 1 segundo
6. Usar os controles da UI para enviar comandos
7. Pressionar "ATUALIZAR" no terminal de logs para ver F091
```

---

## 📝 Notas de Desenvolvimento

- **Scans no Boot**: O WiFi e BLE Scan são disparados no primeiro ciclo do `loop()`, após o servidor GATT estar de pé, evitando o erro `ble_svc_gap_init`.
- **Fragmentação**: O padding de bytes adicionado por Android/iOS ao fim dos pacotes BLE é descartado usando o campo `total_len` do cabeçalho.
- **Memória**: Uso de `StaticJsonDocument` com tamanhos fixos e `.reserve()` em Strings para evitar fragmentação do heap do ESP32.
