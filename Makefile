app:
	./build.sh

# build/PintPour-macos.zip, for Apple silicon and Intel.
release:
	ARCHS="arm64 x86_64" ./build.sh
	rm -f build/PintPour-macos.zip
	ditto -c -k --norsrc --noextattr --keepParent build/PintPour.app build/PintPour-macos.zip

test:
	./build.sh test

# Quits a running copy, replaces it and starts the new one.
install: app
	-pkill -x PintPour && sleep 1
	rm -rf /Applications/PintPour.app
	cp -R build/PintPour.app /Applications/
	open /Applications/PintPour.app

uninstall:
	-pkill -x PintPour
	rm -rf /Applications/PintPour.app

.PHONY: app release test install uninstall
