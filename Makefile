app:
	./build.sh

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

.PHONY: app test install uninstall
