.PHONY: test test-mac test-ext app app-debug run ping ext ext-watch icons clean

test: test-mac test-ext

test-mac:
	swift test --package-path mac

test-ext:
	cd extension && npm run check

app:
	./scripts/build-app.sh release

app-debug:
	./scripts/build-app.sh debug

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
