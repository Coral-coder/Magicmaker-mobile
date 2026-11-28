# Part 'db' host tests (docs/SYNC_P2_FIRMWARE_PLAN.md §4.12): included by Makefile, which defines
# CXX, CXXFLAGS_17, CXXFLAGS_11, HERE, BUILD and HEADERS first.
#
#   test_hub_db     (C++17, ASan+UBSan)  the hub library store: format, accept==apply, flush/reload,
#                                        durability, power-loss, compaction, recovery, feed,
#                                        capacity/eviction, collisions, gating, peers, reset,
#                                        reserveLive, and PosixStorage conformance.
#   hub_db_smoke11  (gnu++11 -Werror)    hub_db.h + the back-ends stay C++11 clean.

DB_HEADERS := $(HERE)../../hub_db.h $(HERE)../../hub_ports.h $(HERE)../../storage_posix.h \
              $(HERE)storage_mem.h $(HERE)kv_mem.h $(HERE)hub_db_seed.h $(HEADERS)

$(BUILD)/test_hub_db: $(HERE)test_hub_db.cc $(HERE)json_mini.hpp $(DB_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_17) -o $@ $(HERE)test_hub_db.cc

$(BUILD)/hub_db_smoke11: $(HERE)hub_db_smoke11.cc $(DB_HEADERS) | $(BUILD)
	$(CXX) $(CXXFLAGS_11) -o $@ $(HERE)hub_db_smoke11.cc
