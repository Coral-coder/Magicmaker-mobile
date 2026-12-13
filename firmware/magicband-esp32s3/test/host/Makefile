# Host tests for the MagicBand ESP32-S3 firmware. make test
CXX ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall -Wextra -ffp-contract=off -fsanitize=address,undefined -fno-sanitize-recover=all
VECTORS := ../../../../ios/BandFrameCheck/vectors.txt.gz
HDRS := ../../band_engine.h ../../band_receive.h ../../strip_map.h ../../looks.h ../../heard_filter.h ../../heard_store.h

all: vectors_test fma_test receive_test looks_test heard_filter_test heard_store_test

%: %.cpp $(HDRS)
	$(CXX) $(CXXFLAGS) -o $@ $<

test: all
	zcat $(VECTORS) | ./vectors_test
	./receive_test
	./looks_test
	./fma_test
	./heard_filter_test
	./heard_store_test

clean:
	rm -f vectors_test fma_test receive_test looks_test heard_filter_test heard_store_test vt_fast vt_o0

.PHONY: all test clean
