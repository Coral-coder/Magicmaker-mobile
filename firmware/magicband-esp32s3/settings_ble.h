// Bluetooth settings service of the MagicBand strip (UUIDs shared with the Magic Maker app,
// ios/MagicMaker/BLE/StripSettingsClient.swift, and the nRF52840 wake board).
#pragma once

// Service the strip advertises while it is awake.
#define STRIP_SERVICE_UUID "3F040001-74B3-44E0-ADD8-BD9661C7E3FA"
// READ: the settings as "key=value" lines.
#define STRIP_SETTINGS_UUID "3F040002-74B3-44E0-ADD8-BD9661C7E3FA"
// WRITE: one console command, e.g. "leds 24".
#define STRIP_COMMAND_UUID "3F040003-74B3-44E0-ADD8-BD9661C7E3FA"
// NOTIFY: the answer to the last command ("ok", "ok restarting", or the error).
#define STRIP_REPLY_UUID "3F040004-74B3-44E0-ADD8-BD9661C7E3FA"
// Service UUID the app advertises while its strip page is open: the nRF wake board hears it
// and wakes the strip so its settings can be changed.
#define STRIP_WAKE_UUID "3F040010-74B3-44E0-ADD8-BD9661C7E3FA"

struct CmdLine {
    char text[160];
};

// What a console command did (here so Arduino's generated prototypes can name it).
enum CmdResult { CMD_BAD, CMD_DONE, CMD_SAVED, CMD_RESTART, CMD_SLEEP, CMD_ANSWER };
