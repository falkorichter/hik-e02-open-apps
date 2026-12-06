BREW   ?= $(shell brew --prefix)
CFLAGS ?= -O2 -Wall -Wextra
CFLAGS += -I$(BREW)/include/libusb-1.0
# libusb is linked statically: the binary has no Homebrew runtime dependency.
LDLIBS  = $(BREW)/lib/libusb-1.0.a -framework IOKit -framework CoreFoundation -framework Security -lpthread

PREFIX      ?= /usr/local
DAEMON       = org.hikmikro.hikstream
DAEMON_PLIST = /Library/LaunchDaemons/$(DAEMON).plist

hikstream: src/hikstream.c src/index_html.c
	$(CC) $(CFLAGS) $^ -o $@ $(LDLIBS)

# Run hikstream as a root launchd daemon (starts at boot, restarts on replug).
install-daemon: hikstream
	sudo install -d $(PREFIX)/bin
	sudo install -m 755 hikstream $(PREFIX)/bin/hikstream
	sudo install -m 644 packaging/$(DAEMON).plist $(DAEMON_PLIST)
	-sudo launchctl bootout system/$(DAEMON) 2>/dev/null
	sudo launchctl bootstrap system $(DAEMON_PLIST)

uninstall-daemon:
	-sudo launchctl bootout system/$(DAEMON)
	sudo rm -f $(DAEMON_PLIST) $(PREFIX)/bin/hikstream

# Camera extension (QuickTime/Zoom/...). Needs TUIST_DEVELOPMENT_TEAM set.
camera:
	cd camera && tuist generate --no-open
	xcodebuild -project camera/HikCam.xcodeproj -scheme HikCam -configuration Release \
		-derivedDataPath build/camera -allowProvisioningUpdates build
	@echo "Built: build/camera/Build/Products/Release/HikCam.app (copy to /Applications)"

clean:
	rm -rf hikstream build camera/HikCam.xcodeproj camera/HikCam.xcworkspace camera/Derived

.PHONY: clean install-daemon uninstall-daemon camera
