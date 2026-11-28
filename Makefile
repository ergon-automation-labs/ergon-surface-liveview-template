.PHONY: help setup setup-hooks init deps clean run release bump-version publish-release docker-build docker-up docker-down git-push push-and-publish deploy-surface

help:
	@echo "LiveView Surface Template"
	@echo ""
	@echo "Setup (run once in a new clone):"
	@echo "  make setup       - git init (if needed), deps, install githooks"
	@echo "  make setup-hooks - Install git hooks (core.hooksPath = git-hooks)"
	@echo ""
	@echo "Development:"
	@echo "  make deps    - mix deps.get"
	@echo "  make run     - Start Phoenix dev server (mix phx.server)"
	@echo "  make clean   - mix clean"
	@echo ""
	@echo "Docker (for multi-app bundling):"
	@echo "  make docker-build - Build Docker image (release inside container)"
	@echo "  make docker-up    - Start containers (docker-compose up)"
	@echo "  make docker-down  - Stop containers (docker-compose down)"
	@echo ""
	@echo "Release & Deploy:"
	@echo "  make release         - Build OTP release locally"
	@echo "  make bump-version    - Bump mix.exs first (BUMP=patch|minor|major); the version IS the release signal"
	@echo "  make publish-release - Build, tarball, and publish to GitHub"
	@echo "  make git-push        - Push to origin main (triggers pre-push: build release, publish)"
	@echo "  make push-and-publish - git push + explicit publish-release"
	@echo "  make deploy-surface  - Deploy to production via bot_army_infra"
	@echo ""

setup: init deps setup-hooks
	@echo "✓ Setup complete. Run 'make run' to start; push to main to build and publish release."

setup-hooks:
	@git config core.hooksPath git-hooks
	@echo "✓ Git hooks installed (core.hooksPath = git-hooks)"

init:
	@if [ ! -d .git ]; then git init; echo "Git initialized."; else echo "Git already initialized."; fi

deps:
	mix deps.get

compile:
	mix compile

test:
	mix test

run: deps compile
	@echo "Starting Phoenix dev server..."
	mix phx.server

clean:
	mix clean

release:
	MIX_ENV=prod mix release --overwrite
	@scripts/prune_release_artifacts.sh --build-tree --apply
	@echo "✓ Release built in _build/prod/rel/"

## Bump mix.exs. A surface has no release signal of its own, so the version IS
## the signal: pushing a change without bumping re-cuts a version that is already
## published, which clobbers its release and leaves the deploy with nothing to do
## — green everywhere, old code still serving. `scripts/check_surface_version.sh`
## runs first in both this repo's publish-release and its pre-push hook, and
## refuses that; this is how you satisfy it.
##
## Never edit the version by hand for this: bump_version.sh targets the version
## key and nothing else.
bump-version:
	@if [ -z "$(BUMP)" ]; then echo "Usage: make bump-version BUMP=major|minor|patch"; exit 1; fi
	@if [ ! -f mix.exs ]; then echo "✗ Not found: mix.exs"; exit 1; fi
	@OLD=$$(awk -F'"' '/version:/{print $$2; exit}' mix.exs); \
	bash scripts/bump_version.sh mix.exs $(BUMP) > /dev/null; \
	NEW=$$(awk -F'"' '/version:/{print $$2; exit}' mix.exs); \
	echo "✓ Bumped: $$OLD → $$NEW"; \
	echo "  Next: commit, then make push (which publishes it), then deploy."

prune-releases:
	@scripts/prune_release_artifacts.sh $(if $(APPLY),--apply,)
	@echo ""
	@echo "  Dry run by default. Add APPLY=1 to delete:  make prune-releases APPLY=1"

publish-release: release
	@SURFACE_REPO=$$(git remote get-url origin | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$$##'); \
	./scripts/check_surface_version.sh "$$(awk -F'"' '/version:/{print $$2; exit}' mix.exs)" "$$SURFACE_REPO"
	@echo "Publishing to GitHub..."
	@RELEASE_NAME="surface_liveview_template"; \
	VERSION=$$(cat _build/prod/rel/$$RELEASE_NAME/releases/start_erl.data | awk '{print $$2}'); \
	tar -czf $$RELEASE_NAME-$$VERSION.tar.gz -C _build/prod/rel $$RELEASE_NAME/; \
	gh release create v$$VERSION $$RELEASE_NAME-$$VERSION.tar.gz --draft=false; \
	echo "✓ Published v$$VERSION"

docker-build:
	docker-compose build
	@echo "✓ Docker image built"

docker-up:
	docker-compose up -d
	@echo "✓ Containers started (run 'make docker-down' to stop)"

docker-down:
	docker-compose down
	@echo "✓ Containers stopped"

push: test compile
	@echo "✅ All validations passed"
	@echo "$$(date +%s)" > .push-validated
	@echo "✓ Proof-of-validation created"
	@git push origin main
	@$(MAKE) publish-after-push

git-push:
	@SURFACE_NAME=surface_liveview_template; \
	LOG_FILE="/tmp/.git-push-$$SURFACE_NAME-$$-$$(date +%s).log"; \
	echo "📋 Logging to: $$LOG_FILE" && \
	echo "=== GIT PUSH ($$SURFACE_NAME) ===" > "$$LOG_FILE" && \
	echo "Timestamp: $$(date)" >> "$$LOG_FILE" && \
	echo "Surface: $$SURFACE_NAME" >> "$$LOG_FILE" && \
	echo "" >> "$$LOG_FILE" && \
	if git push -u origin main >> "$$LOG_FILE" 2>&1; then \
		echo "✅ Push succeeded"; \
		echo "✅ PUSH COMPLETE" >> "$$LOG_FILE"; \
	else \
		echo "❌ Push failed (see log)"; \
		echo "❌ PUSH FAILED" >> "$$LOG_FILE"; \
		tail -30 "$$LOG_FILE"; \
		exit 1; \
	fi && \
	echo "📋 Full log: $$LOG_FILE"

push-and-publish: git-push publish-release
	@echo "✓ Pushed and published successfully"

deploy-surface:
	@INFRA_DIR=$$(cd $(CURDIR) && while [ ! -d "bots/bot_army_infra" ]; do cd ..; done; pwd)/bots/bot_army_infra; \
	$(MAKE) -C $$INFRA_DIR deploy-surface SURFACE=surface_liveview_template

.PHONY: publish-after-push
## Publish after a successful push.
##
## A pre-push hook cannot tag the commit it is pushing: the remote does not have
## that sha yet, and `gh release create --target <sha>` answers HTTP 422, while
## omitting the target tags the parent commit. So the hook only validates and
## the push path publishes.
##
## A tooling-only push leaves the version unchanged and already released. That
## is not a failure, and re-creating the tag is not possible — say so and stop.
publish-after-push:
	@ver=$$(sed -n 's/^[[:space:]]*version:[[:space:]]*"\([^"]*\)".*/\1/p' mix.exs | head -n 1); \
	if [ -z "$$ver" ]; then echo "publish-after-push: no version found in mix.exs"; exit 1; fi; \
	if gh release view "v$$ver" >/dev/null 2>&1; then \
		echo "✓ v$$ver already published — nothing to release (bump the version to publish code changes)"; \
	else \
		$(MAKE) publish-release; \
	fi
