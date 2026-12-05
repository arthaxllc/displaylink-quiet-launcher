CC ?= clang
CFLAGS ?= -Wall -Wextra -Werror -O2
ARCHFLAGS ?= -arch arm64 -arch x86_64
LDFLAGS := -framework CoreGraphics -framework Security -framework CoreFoundation
CODESIGN_IDENTITY ?= -
BUNDLE_ID := com.arthaxllc.displaylink-quiet-launcher

BUILD_DIR := build
SRC := src/displaylink_quiet_launcher.c
BIN := $(BUILD_DIR)/displaylink-quiet-launcher
TEST_BIN := $(BUILD_DIR)/displaylink-quiet-launcher-test

.PHONY: all build test test-unit test-integration clean

all: build

build: $(BIN)

$(BIN): $(SRC)
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) $(ARCHFLAGS) $(SRC) $(LDFLAGS) -o $(BIN)
	codesign --force --sign "$(CODESIGN_IDENTITY)" --identifier "$(BUNDLE_ID)" $(BIN)

$(TEST_BIN): $(SRC)
	@mkdir -p $(BUILD_DIR)
	$(CC) $(CFLAGS) -DALLOW_TEST_TARGET $(SRC) $(LDFLAGS) -o $(TEST_BIN)
	codesign --force --sign "-" --identifier "$(BUNDLE_ID).test" $(TEST_BIN)

test-unit: $(BIN) $(TEST_BIN)
	@./tests/test_unit.sh "$(BIN)" "$(TEST_BIN)"

test-integration: $(TEST_BIN)
	@./tests/test_controlcenter_integration.sh "$(TEST_BIN)"

test: test-unit test-integration

clean:
	rm -rf $(BUILD_DIR)
