NAME      := AsciiReef
SAVER     := build/$(NAME).saver
MIN_OS    := 13.0
ARCHS     := arm64 x86_64
SWIFTC    := xcrun swiftc
# the checks of exclusive access the runtime makes cost a quarter of the frame, and the scene has one owner
OPT       := -O -wmo -enforce-exclusivity=unchecked
SWIFTFLAGS := $(OPT) -swift-version 5 -parse-as-library -module-name $(NAME)

CORE      := $(addprefix Sources/AsciiReef/,Core.swift CellBuffer.swift Seabed.swift Fish.swift Crab.swift Jellyfish.swift Anemone.swift Habitat.swift Reef.swift Weed.swift Kelp.swift Clam.swift Aquarium.swift Forest.swift Scene.swift Renderer.swift)
SOURCES   := $(wildcard Sources/AsciiReef/*.swift)
INSTALL_DIR := $(HOME)/Library/Screen Savers

# Signing. The default is an ad-hoc signature, which is enough for a copy you
# build yourself. For a copy other people download, pass a Developer ID:
#   make notarize SIGN_ID="Developer ID Application: Your Name (TEAMID)"
# Notarization uses an App Store Connect API key when NOTARY_KEY is set
# (with NOTARY_KEY_ID and NOTARY_ISSUER), otherwise a profile saved with
# `xcrun notarytool store-credentials ascii-reef`.
# SIGN_KEYCHAIN picks the keychain that holds the identity.
SIGN_ID        ?= -
SIGN_KEYCHAIN  ?=
NOTARY_PROFILE ?= ascii-reef
NOTARY_KEY     ?=
NOTARY_KEY_ID  ?=
NOTARY_ISSUER  ?=
ifeq ($(SIGN_ID),-)
SIGN_FLAGS := --force --sign -
else
SIGN_FLAGS := --force --options runtime --timestamp --sign "$(SIGN_ID)" $(if $(SIGN_KEYCHAIN),--keychain "$(SIGN_KEYCHAIN)")
endif
ifneq ($(NOTARY_KEY),)
NOTARY_AUTH := --key "$(NOTARY_KEY)" --key-id "$(NOTARY_KEY_ID)" --issuer "$(NOTARY_ISSUER)"
else
NOTARY_AUTH := --keychain-profile "$(NOTARY_PROFILE)"
endif

.PHONY: all saver install uninstall run reef aquarium forest check crab jelly stage music thumbnail frame promo zip notarize dmg clean wallpaper wallpaper-on wallpaper-off

all: saver

saver: $(SAVER)

build/%/$(NAME): $(SOURCES)
	@mkdir -p $(dir $@)
	$(SWIFTC) $(SWIFTFLAGS) -target $*-apple-macos$(MIN_OS) \
		-emit-library -Xlinker -bundle -o $@ $(SOURCES)

$(SAVER): $(foreach a,$(ARCHS),build/$(a)/$(NAME)) Resources/Info.plist Resources/ambient.m4a
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources
	lipo -create $(foreach a,$(ARCHS),build/$(a)/$(NAME)) -output $@/Contents/MacOS/$(NAME)
	cp Resources/Info.plist $@/Contents/Info.plist
	cp Resources/ambient.m4a $@/Contents/Resources/
	@if [ -f Resources/thumbnail.png ]; then cp Resources/thumbnail*.png $@/Contents/Resources/; fi
	codesign $(SIGN_FLAGS) $@
	@echo "built $@"

install: $(SAVER)
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALL_DIR)/$(NAME).saver"
	cp -R $(SAVER) "$(INSTALL_DIR)/"
	@# hosts and the agent hold on to the old code until they are restarted
	-killall legacyScreenSaver WallpaperAgent 2>/dev/null; true
	@echo "installed to $(INSTALL_DIR)/$(NAME).saver"
	@echo "choose it in System Settings > Screen Saver (under Other)"

uninstall:
	rm -rf "$(INSTALL_DIR)/$(NAME).saver"

# a small host that loads the bundle like the system does
build/reef-host: Tools/host/main.swift
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 Tools/host/main.swift -o $@

# look at it in a window, with sound: the scene the options choose, or one by name
run: $(SAVER) build/reef-host
	build/reef-host $(SAVER)

reef aquarium forest: $(SAVER) build/reef-host
	build/reef-host $(SAVER) --scene $@

# load the bundle and draw a second's worth of frames without showing anything
check: $(SAVER) build/reef-host
	build/reef-host $(SAVER) --preview --frames 30
	build/reef-host $(SAVER) --mute --frames 30 --scene reef
	build/reef-host $(SAVER) --mute --frames 30 --scene aquarium
	build/reef-host $(SAVER) --mute --frames 30 --scene forest

# the off-screen renderer: `make frame` writes build/frame.png
build/reef-render: $(CORE) Tools/render/main.swift
	@mkdir -p build
	$(SWIFTC) $(OPT) -swift-version 5 -module-name ReefRender $(CORE) Tools/render/main.swift -o $@

# the crab alone, close up, in a window: 1 switches how its legs are drawn, 2 its restless fits
build/reef-crab: $(CORE) Tools/crab/main.swift
	@mkdir -p build
	$(SWIFTC) $(OPT) -swift-version 5 -module-name ReefCrab $(CORE) Tools/crab/main.swift -o $@

crab: build/reef-crab
	build/reef-crab

# a jellyfish in open water: 1-5 how many, [ and ] its tentacles, , and . its mouth arms, ; and ' its weight, - and = its size
build/reef-jelly: $(CORE) Tools/jelly/main.swift
	@mkdir -p build
	$(SWIFTC) $(OPT) -swift-version 5 -module-name ReefJelly $(CORE) Tools/jelly/main.swift -o $@

jelly: build/reef-jelly
	build/reef-jelly

# what "Options…" opens: a scene in a window with its options beside it, changed while it runs
stage: $(SAVER) build/reef-host
	build/reef-host $(SAVER) --options

frame: build/reef-render
	build/reef-render --size 1512x982 --scale 2 --times 14.5 --out build/frame.png

thumbnail: build/reef-render
	build/reef-render --size 720x450 --scale 1 --times 96 --still --no-hud --out build/thumb.png
	sips -z 180 288 build/thumb.png --out Resources/thumbnail.png >/dev/null
	sips -z 360 576 build/thumb.png --out Resources/thumbnail@2x.png >/dev/null

# the music is generated, not recorded: `make music` writes it again
build/reef-music: Tools/music/main.swift
	@mkdir -p build
	$(SWIFTC) -O -wmo -swift-version 5 Tools/music/main.swift -o $@

music: build/reef-music
	build/reef-music build/ambient.wav
	afconvert -f m4af -d aac -b 160000 -q 127 build/ambient.wav Resources/ambient.m4a

# preview clips with sound, 16:9 and 9:16 (needs ffmpeg)
promo: build/reef-render
	@mkdir -p promo
	ffmpeg -v error -y -ss 26 -t 34 -i Resources/ambient.m4a \
		-af "afade=t=in:d=1.5,afade=t=out:st=31:d=3,volume=4dB" build/bed.wav
	for spec in horizontal:1920x1080 vertical:1080x1920; do \
		build/reef-render --size $${spec#*:} --scale 1 --video 1.5,34,30 2>/dev/null | \
		ffmpeg -v error -y -f rawvideo -pix_fmt bgra -s $${spec#*:} -r 30 -i - -i build/bed.wav \
			-c:v libx264 -preset slow -crf 17 -pix_fmt yuv420p -vf "fade=t=out:st=33:d=1" \
			-c:a aac -b:a 192k -shortest -movflags +faststart promo/ascii-reef-$${spec%%:*}.mp4; \
	done

zip: $(SAVER)
	cd build && rm -f $(NAME).saver.zip && ditto -c -k --keepParent $(NAME).saver $(NAME).saver.zip

# sign with SIGN_ID, send to Apple, staple the ticket, zip again
notarize: zip
	@if [ "$(SIGN_ID)" = "-" ]; then echo "set SIGN_ID to a Developer ID Application identity"; exit 1; fi
	xcrun notarytool submit build/$(NAME).saver.zip $(NOTARY_AUTH) --wait
	xcrun stapler staple $(SAVER)
	cd build && rm -f $(NAME).saver.zip && ditto -c -k --keepParent $(NAME).saver $(NAME).saver.zip
	xcrun stapler validate $(SAVER)
	spctl --assess --type install -vv $(SAVER) || true

# a disk image for people who install apps by dragging: the saver, a link to
# /Library/Screen Savers and a background that says what to do. Run it after
# `make notarize` so the saver inside already carries its ticket; with SIGN_ID
# set the image itself is signed, notarized and stapled too.
DMG := build/$(NAME).dmg

build/dmg-background: Tools/dmg/main.swift
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 Tools/dmg/main.swift -o $@

build/dmg-bg.tiff: build/reef-render build/dmg-background
	build/reef-render --size 660x420 --scale 2 --times 14.5 --no-hud --out build/dmg-frame.png
	build/dmg-background build/dmg-frame.png build/dmg-bg.png 1
	build/dmg-background build/dmg-frame.png build/dmg-bg@2x.png 2
	tiffutil -cathidpicheck build/dmg-bg.png build/dmg-bg@2x.png -out $@

dmg: build/dmg-bg.tiff
	@test -d $(SAVER) || { echo "build the saver first (make notarize)"; exit 1; }
	rm -rf build/dmg $(DMG) build/rw.dmg
	mkdir -p build/dmg/.background
	cp -R $(SAVER) build/dmg/
	ln -s "/Library/Screen Savers" "build/dmg/Screen Savers"
	cp build/dmg-bg.tiff build/dmg/.background/background.tiff
	hdiutil create -quiet -srcfolder build/dmg -volname "$(NAME)" -fs HFS+ -format UDRW build/rw.dmg
	hdiutil attach -quiet -nobrowse -noautoopen -mountpoint build/mnt build/rw.dmg
	osascript Tools/dmg/layout.applescript "$(CURDIR)/build/mnt" "$(NAME).saver"
	sync; hdiutil detach -quiet build/mnt
	hdiutil convert -quiet build/rw.dmg -format UDZO -imagekey zlib-level=9 -o $(DMG)
	rm -f build/rw.dmg
	@if [ "$(SIGN_ID)" != "-" ]; then \
		codesign --force --timestamp --sign "$(SIGN_ID)" $(if $(SIGN_KEYCHAIN),--keychain "$(SIGN_KEYCHAIN)") $(DMG) && \
		xcrun notarytool submit $(DMG) $(NOTARY_AUTH) --wait && \
		xcrun stapler staple $(DMG) && \
		spctl --assess --type open --context context:primary-signature -vv $(DMG); \
	fi
	@echo "built $(DMG)"

# the saver as the desktop picture: every screen, under the icons and all windows
WALLPAPER_AGENT := $(HOME)/Library/LaunchAgents/com.a0s.AsciiReef.wallpaper.plist

build/reef-wallpaper: Tools/wallpaper/main.swift
	@mkdir -p build
	$(SWIFTC) -O -swift-version 5 Tools/wallpaper/main.swift -o $@

# VIDEO=file shows that video in characters instead of a scene, in `make wallpaper` and `make wallpaper-on`
VIDEO_PATH = $(if $(filter /% ~%,$(firstword $(VIDEO))),$(VIDEO),$(CURDIR)/$(VIDEO))
# FILM=file plays that video as it is, one already made in characters
FILM_PATH = $(if $(filter /% ~%,$(firstword $(FILM))),$(FILM),$(CURDIR)/$(FILM))

# five seconds on the desktop, then a report
wallpaper: $(SAVER) build/reef-wallpaper
	build/reef-wallpaper $(SAVER) --seconds 5 $(if $(VIDEO),--video "$(VIDEO_PATH)")$(if $(FILM), --film "$(FILM_PATH)")

# for good: started at login, started again if it stops
wallpaper-on: $(SAVER) build/reef-wallpaper
	mkdir -p $(HOME)/Library/LaunchAgents
	sed -e 's|@DIR@|$(CURDIR)|g' -e 's|<!--@VIDEO@-->|$(if $(VIDEO),<string>--video</string><string>$(VIDEO_PATH)</string>)$(if $(FILM),<string>--film</string><string>$(FILM_PATH)</string>)|' \
		Tools/wallpaper/agent.plist > "$(WALLPAPER_AGENT)"
	-launchctl bootout gui/$$(id -u) "$(WALLPAPER_AGENT)" 2>/dev/null; true
	launchctl bootstrap gui/$$(id -u) "$(WALLPAPER_AGENT)"
	@echo "the reef is the desktop picture; make wallpaper-off takes it away"

wallpaper-off:
	-launchctl bootout gui/$$(id -u) "$(WALLPAPER_AGENT)" 2>/dev/null; true
	rm -f "$(WALLPAPER_AGENT)"

clean:
	rm -rf build
