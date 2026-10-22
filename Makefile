.PHONY: test test-mac test-ext tools app app-debug run ping ext ext-watch icons dmg pkg installer-art clean

test: test-mac test-ext

test-mac:
	swift test --package-path mac

test-ext:
	cd extension && npm run check

tools:
	/usr/bin/python3 -I scripts/fetch-tools.py

app:
	./scripts/build-app.sh release

app-debug:
	BUNDLE_TOOLS=0 ./scripts/build-app.sh debug

dmg:
	./scripts/make-dmg.sh

pkg:
	./scripts/make-pkg.sh

installer-art:
	swift scripts/make-installer-art.swift installer/resources/background.png

run: app
	open build/VidGrab.app

ping:
	./scripts/host-ping.py

ext:
	cd extension && npm ci && npm run build

ext-watch:
	cd extension && npm run watch

icons:
	swift scripts/make-icons.swift extension/static/icons
	./scripts/make-app-icon.sh

clean:
	rm -rf build mac/.build extension/dist
