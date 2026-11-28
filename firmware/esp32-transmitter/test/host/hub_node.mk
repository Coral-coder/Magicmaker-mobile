# Part 'node' host tests (docs/SYNC_P2_FIRMWARE_PLAN.md §5.13): included by Makefile, which defines
# CXX, CXXFLAGS_17, HERE, BUILD and HEADERS first.
#
#   test_hub_node    (C++17, ASan+UBSan)  the hub node's building blocks in isolation: Outbox
#                                         (FIFO/priority, fragmentation, overflow rules), TaskTable,
#                                         HubWallClock, Roster, and node-level frame fuzz / slot
#                                         policy / backpressure edges.
#   test_hub_replay  (C++17, ASan+UBSan)  byte-for-byte transcript replay (the SYNC transcripts) plus
#                                         a randomised multi-device loopback over the hub simulator.
#   hub_node_smoke11 (gnu++11 -Werror)    every node header stays C++11 / -fno-rtti clean with no
#                                         Arduino, NimBLE or FreeRTOS type.

NODE_HEADERS := $(HERE)hub_sim.h $(HERE)fake_hub_db.h $(wildcard $(HERE)../../hub_*.h) $(HEADERS)
NODE_PURE_HEADERS := $(wildcard $(HERE)../../hub_*.h) $(HEADERS)

$(BUILD)/test_hub_node: $(HERE)test_hub_node.cc $(HERE)json_mini.hpp $(NODE_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_hub_node.cc

$(BUILD)/test_hub_replay: $(HERE)test_hub_replay.cc $(HERE)json_mini.hpp $(NODE_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_hub_replay.cc

$(BUILD)/hub_node_smoke11: $(HERE)hub_node_smoke11.cc $(NODE_PURE_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_11) -o $@ $(HERE)hub_node_smoke11.cc
