# Droid beacon host test: included by Makefile, which defines CXX, CXXFLAGS_17, HERE and BUILD first.
#
#   test_droid_beacon   (C++17, ASan+UBSan)  droid_beacon.h: the Galaxy's Edge location and droid
#                                            beacon payload bytes and decode, pinned to the known-good
#                                            vectors (firmware/iOS parity, from Droid-Toolbox v0.83)
#
#   make droid          build and run this only

.PHONY: droid

all: $(BUILD)/test_droid_beacon

test: droid

droid: $(BUILD)/test_droid_beacon
	$(BUILD)/test_droid_beacon

$(BUILD)/test_droid_beacon: $(HERE)test_droid_beacon.cc $(HERE)../../droid_beacon.h | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_droid_beacon.cc
