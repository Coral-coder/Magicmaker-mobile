# Pager library-search names and band engine host tests: included by Makefile, which defines CXX,
# CXXFLAGS_17, CXXFLAGS_11, HERE and BUILD first.
#
#   test_band_names   (C++17, ASan+UBSan)  band_names.h: the palette, bandE9Body (the band's
#                                          record walk), bandDescribe, and bandLabel against every
#                                          packet of the app's parity vectors (ios/ParityCheck)
#   test_band_engine  (C++17, ASan+UBSan)  band_engine.h frame-for-frame against the 8,241 E9
#                                          effects captured from the band firmware (ios/BandFrameCheck)
#   band_smoke11      (gnu++11 -Werror)    both headers stay clean in the Arduino-ESP32 2.0.17 standard
#
#   make bandnames    build and run these three only

BAND_HEADERS := $(HERE)../../band_names.h $(HERE)../../band_engine.h
BAND_PARITY_VECTORS ?= $(abspath $(HERE)/../../../../ios/ParityCheck/vectors.json)
BAND_FRAME_VECTORS ?= $(abspath $(HERE)/../../../../ios/BandFrameCheck/vectors.txt.gz)

.PHONY: bandnames

all: $(BUILD)/test_band_names $(BUILD)/test_band_engine $(BUILD)/band_smoke11

test: bandnames

bandnames: $(BUILD)/test_band_names $(BUILD)/test_band_engine $(BUILD)/band_smoke11
	$(BUILD)/band_smoke11
	$(BUILD)/test_band_names $(BAND_PARITY_VECTORS)
	zcat $(BAND_FRAME_VECTORS) | $(BUILD)/test_band_engine

$(BUILD)/test_band_names: $(HERE)test_band_names.cc $(HERE)json_mini.hpp $(BAND_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -ffp-contract=off -o $@ $(HERE)test_band_names.cc

$(BUILD)/test_band_engine: $(HERE)test_band_engine.cc $(HERE)../../band_engine.h | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -ffp-contract=off -o $@ $(HERE)test_band_engine.cc

$(BUILD)/band_smoke11: $(HERE)band_smoke11.cc $(BAND_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_11) -ffp-contract=off -o $@ $(HERE)band_smoke11.cc
