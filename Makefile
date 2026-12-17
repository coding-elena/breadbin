# Breadbin build
BUILD   := build
KSRC    := $(wildcard src/kernel/*.s)
KOBJ    := $(patsubst src/kernel/%.s,$(BUILD)/k/%.o,$(KSRC))
PROGS   := $(patsubst src/bin/%.s,%,$(wildcard src/bin/*.s))
CX      := $(patsubst %,$(BUILD)/root/bin/%,$(PROGS))
LIBSRC  := $(wildcard src/lib/*.s)
LIBOBJ  := $(BUILD)/lib/breadbin.lib
ROOTSRC := $(shell find rootfs -type f)

.PHONY: all clean test test-host test-ntsc test-openroms webdemo video run run-fast run-reu run-d81 run-tty
.PHONY: up9600 run-up9600 test-up9600 u64 test-u64
.SECONDARY:
all: $(BUILD)/breadbin.d64 $(BUILD)/breadbin.d81

# Two kernels, one per serial interface (docs/design-userport.md):
#   ACIA   (default)  a SwiftLink / Turbo232 cartridge: build/breadbin.{prg,d64,d81}
#   UP9600 (make up9600)  the userport, Dallmann's 9600-baud wiring:
#          build/breadbin-up9600.{prg,d64,d81}
# Only the kernel differs (assembled with -D UP9600); the programs are shared.
#   U64    (make u64)  an Ultimate 64 / Ultimate-II+: the ACIA kernel plus a
#          check for the command interface (UCI) at boot (-D U64), and the
#          network programs built with -D UCI: build/breadbin-u64.{prg,d64,d81}
#          (docs/superpowers/plans/2026-12-17-u64-uci.md)
KOBJ_UP := $(patsubst src/kernel/%.s,$(BUILD)/k-up9600/%.o,$(KSRC))
KOBJ_U64 := $(patsubst src/kernel/%.s,$(BUILD)/k-u64/%.o,$(KSRC))
UCIPROGS := ipaddr telnet fetch lmb fastfetch
UCX     := $(patsubst %,$(BUILD)/ubin/%,$(UCIPROGS))

$(BUILD)/k/%.o: src/kernel/%.s src/kernel/k.inc include/breadbin.inc include/version.inc
	@mkdir -p $(dir $@)
	ca65 -g -I src/kernel $< -o $@

$(BUILD)/k-up9600/%.o: src/kernel/%.s src/kernel/k.inc include/breadbin.inc include/version.inc
	@mkdir -p $(dir $@)
	ca65 -g -D UP9600 -I src/kernel $< -o $@

$(BUILD)/k-u64/%.o: src/kernel/%.s src/kernel/k.inc include/breadbin.inc include/version.inc
	@mkdir -p $(dir $@)
	ca65 -g -D U64 -I src/kernel $< -o $@

$(BUILD)/k-u64/main.o: src/kernel/uci_probe.inc

$(BUILD)/breadbin.prg: $(KOBJ) src/kernel.cfg
	ld65 -C src/kernel.cfg -m $(BUILD)/kernel.map -Ln $(BUILD)/kernel.lbl -o $@ $(KOBJ)

$(BUILD)/breadbin-up9600.prg: $(KOBJ_UP) src/kernel.cfg
	ld65 -C src/kernel.cfg -m $(BUILD)/kernel-up9600.map -Ln $(BUILD)/kernel-up9600.lbl -o $@ $(KOBJ_UP)

$(BUILD)/breadbin-u64.prg: $(KOBJ_U64) src/kernel.cfg
	ld65 -C src/kernel.cfg -m $(BUILD)/kernel-u64.map -Ln $(BUILD)/kernel-u64.lbl -o $@ $(KOBJ_U64)

$(BUILD)/lib/%.o: src/lib/%.s include/breadbin.inc
	@mkdir -p $(dir $@)
	ca65 -g $< -o $@

$(LIBOBJ): $(patsubst src/lib/%.s,$(BUILD)/lib/%.o,$(LIBSRC))
	rm -f $@
	ar65 a $@ $^

$(BUILD)/p/%.o: src/bin/%.s include/breadbin.inc include/version.inc
	@mkdir -p $(dir $@)
	ca65 -g $< -o $@

# telnet is screen.s assembled with TELNET defined
$(BUILD)/p/telnet.o: src/bin/screen.s

# the U64 disk's network programs: the same sources with UCI defined
$(BUILD)/p-u64/%.o: src/bin/%.s include/breadbin.inc include/version.inc
	@mkdir -p $(dir $@)
	ca65 -g -D UCI $< -o $@

$(BUILD)/p-u64/telnet.o: src/bin/screen.s

$(BUILD)/ubin/%: $(BUILD)/p-u64/%.o $(LIBOBJ) src/prog.cfg tools/cx.py
	@mkdir -p $(dir $@)
	ld65 -C src/prog.cfg -S 0 -Ln $(BUILD)/p-u64/$*.lbl -o $(BUILD)/p-u64/$*.0 $< $(LIBOBJ)
	ld65 -C src/prog.cfg -S 256 -o $(BUILD)/p-u64/$*.1 $< $(LIBOBJ)
	python3 tools/cx.py $(BUILD)/p-u64/$*.0 $(BUILD)/p-u64/$*.1 $(BUILD)/p-u64/$*.lbl $@

# link twice (origin $0000 and $0100) and diff into a relocatable CX file
$(BUILD)/root/bin/%: $(BUILD)/p/%.o $(LIBOBJ) src/prog.cfg tools/cx.py
	@mkdir -p $(dir $@) $(BUILD)/p
	ld65 -C src/prog.cfg -S 0 -Ln $(BUILD)/p/$*.lbl -o $(BUILD)/p/$*.0 $< $(LIBOBJ)
	ld65 -C src/prog.cfg -S 256 -o $(BUILD)/p/$*.1 $< $(LIBOBJ)
	python3 tools/cx.py $(BUILD)/p/$*.0 $(BUILD)/p/$*.1 $(BUILD)/p/$*.lbl $@

$(BUILD)/breadbin.d64: $(BUILD)/breadbin.prg $(CX) $(ROOTSRC) tools/mkimage.py
	@mkdir -p $(BUILD)/root
	cp -R rootfs/. $(BUILD)/root/
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin.prg --root $(BUILD)/root --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# the same system on a 1581 disk (3200 blocks; e.g. for an Ultimate)
$(BUILD)/breadbin.d81: $(BUILD)/breadbin.d64
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin.prg --root $(BUILD)/root --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# the UP9600 system: the same root (built with breadbin.d64), its own kernel
up9600: $(BUILD)/breadbin-up9600.d64 $(BUILD)/breadbin-up9600.d81

$(BUILD)/breadbin-up9600.d64: $(BUILD)/breadbin-up9600.prg $(BUILD)/breadbin.d64
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-up9600.prg --root $(BUILD)/root --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

$(BUILD)/breadbin-up9600.d81: $(BUILD)/breadbin-up9600.d64
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-up9600.prg --root $(BUILD)/root --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# the U64 system: the root of breadbin.d64 with the UCI programs over it
u64: $(BUILD)/breadbin-u64.d64 $(BUILD)/breadbin-u64.d81

$(BUILD)/breadbin-u64.d64: $(BUILD)/breadbin-u64.prg $(BUILD)/breadbin.d64 $(UCX)
	rm -rf $(BUILD)/root-u64
	mkdir -p $(BUILD)/root-u64
	cp -R $(BUILD)/root/. $(BUILD)/root-u64/
	cp $(UCX) $(BUILD)/root-u64/bin/
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-u64.prg --root $(BUILD)/root-u64 --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

$(BUILD)/breadbin-u64.d81: $(BUILD)/breadbin-u64.d64
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-u64.prg --root $(BUILD)/root-u64 --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# test image: the system plus the helper programs in tests/progs, as /test/*
TPROGS  := $(patsubst tests/progs/%.s,%,$(wildcard tests/progs/*.s))
TCX     := $(patsubst %,$(BUILD)/troot/test/%,$(TPROGS))

$(BUILD)/tp/%.o: tests/progs/%.s include/breadbin.inc
	@mkdir -p $(dir $@)
	ca65 -g $< -o $@

$(BUILD)/troot/test/%: $(BUILD)/tp/%.o $(LIBOBJ) src/prog.cfg tools/cx.py
	@mkdir -p $(dir $@)
	ld65 -C src/prog.cfg -S 0 -Ln $(BUILD)/tp/$*.lbl -o $(BUILD)/tp/$*.0 $< $(LIBOBJ)
	ld65 -C src/prog.cfg -S 256 -o $(BUILD)/tp/$*.1 $< $(LIBOBJ)
	python3 tools/cx.py $(BUILD)/tp/$*.0 $(BUILD)/tp/$*.1 $(BUILD)/tp/$*.lbl $@

TDATA   := $(wildcard tests/data/*.txt)

$(BUILD)/breadbin-test.d64: $(BUILD)/breadbin.d64 $(TCX) $(TDATA)
	rm -rf $(BUILD)/troot.all
	mkdir -p $(BUILD)/troot.all
	cp -R $(BUILD)/root/. $(BUILD)/troot/. $(BUILD)/troot.all/
	cp $(TDATA) $(BUILD)/troot.all/test/
	echo 'ttyS0 9600 off' > $(BUILD)/troot.all/etc/ttys    # (the tests use the line themselves)
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin.prg --root $(BUILD)/troot.all --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# the same test files with the UP9600 kernel (make test-up9600)
$(BUILD)/breadbin-up9600-test.d64: $(BUILD)/breadbin-up9600.prg $(BUILD)/breadbin-test.d64
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-up9600.prg --root $(BUILD)/troot.all --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

# the same test files on the U64 disk (make test-u64)
$(BUILD)/breadbin-u64-test.d64: $(BUILD)/breadbin-u64.prg $(BUILD)/breadbin-test.d64 $(UCX)
	rm -rf $(BUILD)/troot-u64
	mkdir -p $(BUILD)/troot-u64
	cp -R $(BUILD)/troot.all/. $(BUILD)/troot-u64/
	cp $(UCX) $(BUILD)/troot-u64/bin/
	python3 tools/mkimage.py build $@ --boot $(BUILD)/breadbin-u64.prg --root $(BUILD)/troot-u64 --dev console:1 --dev null:0 --dev ttyS0:2 --dev tty:3

test-host:
	python3 -m unittest discover -s tools -p 'test_*.py'

# system tests run in parallel, one VICE per test class (tools/ptest.py);
# `python3 tools/ptest.py --failed` reruns only what failed
test: all $(BUILD)/breadbin-test.d64 test-host
	python3 tools/ptest.py

# the same tests on an NTSC machine
test-ntsc: all $(BUILD)/breadbin-test.d64
	VICEFLAGS=-ntsc python3 tools/ptest.py

# the system tests on the UP9600 build: VICE's userport RS-232 (UP9600
# wiring) in place of the SwiftLink (BB_SERIAL, tests/test_features.py);
# TESTS=tests.test_features.LineProbe runs only some classes
test-up9600: up9600 $(BUILD)/breadbin-up9600-test.d64
	BB_SERIAL=up9600 python3 tools/ptest.py --logdir $(BUILD)/ptest-up9600 $(TESTS)

# the system tests on the U64 disk: VICE has no command interface, so UCI is
# off there and the serial line is the ACIA's, as on breadbin.d64
test-u64: u64 $(BUILD)/breadbin-u64-test.d64
	BB_SERIAL=u64 python3 tools/ptest.py --logdir $(BUILD)/ptest-u64 $(TESTS)

# the same system tests under the MEGA65 Open ROMs (LGPL-3, fetched once)
OPENROMS     := $(BUILD)/openroms
OPENROMS_REV := ad178dbe4d48cd6a317737a8e0e7e662f7e33d32
OPENROMS_URL := https://raw.githubusercontent.com/MEGA65/open-roms/$(OPENROMS_REV)/bin
$(OPENROMS)/%.rom:
	@mkdir -p $(dir $@)
	curl -sfL -o $@ $(OPENROMS_URL)/$*.rom

test-openroms: all $(BUILD)/breadbin-test.d64 $(OPENROMS)/kernal_generic.rom $(OPENROMS)/basic_generic.rom $(OPENROMS)/chargen_openroms.rom
	OPENROMS=$(OPENROMS) python3 tools/ptest.py

# the browser demo (itch.io HTML5): EmulatorJS + VICE on the Open ROMs, booting from the REU
# WEBDEMO = the webdemo kit (EmulatorJS + VICE core), e.g. make webdemo WEBDEMO=~/webdemo
webdemo: all
	@test -n "$(WEBDEMO)" || { echo "set WEBDEMO to the webdemo kit directory"; exit 1; }
	python3 tools/webdemo.py $(WEBDEMO) $(BUILD)/breadbin.prg $(BUILD)/breadbin.d64 $(BUILD)/webdemo

# the YouTube demo video (a typed session, booted like the browser demo)
video: all $(OPENROMS)/kernal_generic.rom $(OPENROMS)/basic_generic.rom $(OPENROMS)/chargen_openroms.rom
	python3 tools/demovideo.py $(OPENROMS) $(BUILD)/breadbin.prg $(BUILD)/breadbin.d64 $(BUILD)/video

run: all
	x64sc -autostart $(BUILD)/breadbin.d64

# boots in a few seconds: the kernel goes straight into RAM (no KERNAL LOAD)
# and VICE runs in warp until the login prompt, then at normal speed.
# More VICE options: make run-fast VICEFLAGS="-reu -reusize 512"
run-fast: all
	python3 tools/runfast.py $(BUILD)/breadbin.prg $(BUILD)/breadbin.d64 $(VICEFLAGS)

run-reu: all
	x64sc -reu -reusize 512 -autostart $(BUILD)/breadbin.d64

# with an emulated SwiftLink: VICE connects its serial line to 127.0.0.1:25232,
# so start a listener first: socat -,raw,echo=0 tcp-listen:25232
run-tty: all
	x64sc -acia1 -acia1base 0xde00 -acia1irq 1 -acia1mode 1 -myaciadev 0 	  -rsdev1 127.0.0.1:25232 -rsdev1baud 9600 -autostart $(BUILD)/breadbin.d64

# with an emulated UP9600 userport interface, on the same TCP line as run-tty
run-up9600: up9600
	x64sc -userportdevice 2 -rsuserup9600 -rsuserdev 0 -rsuserbaud 9600 \
	  -rsdev1 127.0.0.1:25232 -rsdev1baud 9600 -autostart $(BUILD)/breadbin-up9600.d64

run-d81: $(BUILD)/breadbin.d81
	x64sc -drive8type 1581 -autostart $(BUILD)/breadbin.d81

clean:
	rm -rf $(BUILD)
