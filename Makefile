.PHONY: install build hooks

# The version is bumped by each commit (.githooks/pre-commit), not here: an install builds the
# version in version.txt, so installing the same commit twice gives the same version.

ifeq ($(shell uname -s),Linux)
# Linux (GNOME): the app as a user service, and the GNOME Shell extension that draws its screens.
# The first install turns on start at login; after that only the app's switch changes it.
EXTENSION := workholic@joeljacob.tech
SWIFT := PATH="$$HOME/.local/share/swiftly/bin:$$PATH" swift

install: hooks
	@version=$$(cat version.txt); \
	echo "Building Workholic $$version"; \
	$(SWIFT) build -c release --package-path macos --product WorkholicLinux || exit 1; \
	bin=$$($(SWIFT) build -c release --package-path macos --show-bin-path); \
	mkdir -p "$$HOME/.local/bin" "$$HOME/.config/systemd/user"; \
	install -m 755 "$$bin/WorkholicLinux" "$$HOME/.local/bin/workholic"; \
	ext="$$HOME/.local/share/gnome-shell/extensions/$(EXTENSION)"; \
	rm -rf "$$ext"; mkdir -p "$$ext"; cp linux/extension/* "$$ext/"; \
	enabled=$$(gsettings get org.gnome.shell enabled-extensions); \
	case "$$enabled" in \
		*"$(EXTENSION)"*) ;; \
		"@as []"|"[]") gsettings set org.gnome.shell enabled-extensions "['$(EXTENSION)']" ;; \
		*) gsettings set org.gnome.shell enabled-extensions "$${enabled%]}, '$(EXTENSION)']" ;; \
	esac; \
	unit="$$HOME/.config/systemd/user/workholic.service"; \
	first=$$([ -e "$$unit" ] || echo yes); \
	sed "s/@VERSION@/$$version/" linux/workholic.service > "$$unit"; \
	systemctl --user daemon-reload; \
	if [ -n "$$first" ]; then systemctl --user enable workholic.service; fi; \
	systemctl --user restart workholic.service; \
	echo "Installed ~/.local/bin/workholic (version $$version)"; \
	echo "GNOME loads a new or changed extension at the next login: log out and back in once."

build:
	$(SWIFT) build -c release --package-path macos --product WorkholicLinux
else
install: hooks
	@version=$$(cat version.txt); \
	echo "Building Workholic $$version"; \
	macos/scripts/build-app.sh; \
	dest="$$HOME/Applications/Workholic.app"; \
	mkdir -p "$$HOME/Applications"; \
	if pid=$$(pgrep -x Workholic); then kill $$pid || true; sleep 0.5; fi; \
	rm -rf "$$dest"; \
	cp -R macos/dist/Workholic.app "$$dest"; \
	open "$$dest"; \
	echo "Installed $$dest (version $$version)"

build:
	macos/scripts/build-app.sh
endif

# Turns on the hook that bumps version.txt with every commit.
hooks:
	@git config core.hooksPath .githooks
