# Host tests for the hub's SYNC v1 codec (../../sync_*.h) and the relay protocol
# (../../relay_proto.h). g++ only, no dependencies.
#
#   make test          build and run every check (CI: make -C firmware/esp32-transmitter/test/host test)
#   make relay         build and run test_relay only
#   make clean
#
#   test_sync    (C++17)  every group of tools/sync/vectors.json + every transcript (README schema)
#   cxx11_smoke  (gnu++11, the Arduino-ESP32 sketch standard) the headers compile C++11-clean with
#                -Werror, and a phone/hub Session pair handshakes and syncs through the framer
#   test_relay   (C++17)  CMD parsing (power_off, set_low_cutoff, ...), the STATUS object and the
#                         modem-sleep safety net (btsleep_guard.h)
#
# Build outputs go to build/ (git-ignored).

CXX ?= g++
WARN := -Wall -Wextra -Werror -Wshadow -Wpedantic -Wcast-align -Wformat=2 -Wundef
SANITIZE ?= -fsanitize=address,undefined -fno-omit-frame-pointer
CXXFLAGS_17 := -std=c++17 -O1 -g $(WARN) $(SANITIZE)
CXXFLAGS_11 := -std=gnu++11 -Os $(WARN) -Wno-pedantic -fno-rtti $(SANITIZE)

HERE := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
SYNC_DIR ?= $(abspath $(HERE)/../../../../tools/sync)
BUILD := $(HERE)build
HEADERS := $(wildcard $(HERE)../../sync_*.h)
RELAY_HEADERS := $(HERE)../../relay_proto.h $(HERE)../../relay_engine.h $(HERE)../../btsleep_guard.h \
                 $(HERE)../../hub_ports.h $(HEADERS)

include $(HERE)hub_db.mk
include $(HERE)hub_node.mk
include $(HERE)band_names.mk
include $(HERE)droid_beacon.mk

.PHONY: all test relay hubdb hubnode clean

all: $(BUILD)/test_sync $(BUILD)/cxx11_smoke $(BUILD)/test_relay \
     $(BUILD)/test_hub_db $(BUILD)/hub_db_smoke11 \
     $(BUILD)/test_hub_node $(BUILD)/test_hub_replay $(BUILD)/hub_node_smoke11 \
     $(BUILD)/test_heard_filter

test: all
	$(BUILD)/test_heard_filter
	$(BUILD)/cxx11_smoke
	$(BUILD)/test_sync $(SYNC_DIR)
	$(BUILD)/test_relay
	$(BUILD)/hub_db_smoke11
	$(BUILD)/test_hub_db
	$(BUILD)/hub_node_smoke11
	$(BUILD)/test_hub_node
	$(BUILD)/test_hub_replay $(SYNC_DIR)

hubdb: $(BUILD)/test_hub_db $(BUILD)/hub_db_smoke11
	$(BUILD)/hub_db_smoke11
	$(BUILD)/test_hub_db

hubnode: $(BUILD)/test_hub_node $(BUILD)/test_hub_replay $(BUILD)/hub_node_smoke11
	$(BUILD)/hub_node_smoke11
	$(BUILD)/test_hub_node
	$(BUILD)/test_hub_replay $(SYNC_DIR)

relay: $(BUILD)/test_relay
	$(BUILD)/test_relay

$(BUILD)/test_sync: $(HERE)test_sync.cc $(HERE)json_mini.hpp $(HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_sync.cc

$(BUILD)/cxx11_smoke: $(HERE)cxx11_smoke.cc $(HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_11) -o $@ $(HERE)cxx11_smoke.cc

$(BUILD)/test_relay: $(HERE)test_relay.cc $(HERE)json_mini.hpp $(RELAY_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_relay.cc

$(BUILD)/test_heard_filter: $(HERE)test_heard_filter.cc $(HERE)../../heard_filter.h | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_heard_filter.cc

$(BUILD):
	mkdir -p $(BUILD)

clean:
	rm -rf $(BUILD)
