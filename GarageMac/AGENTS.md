# Garage for Mac

Work from the combined repository. Start from origin/main. For a native feature run ./GarageMac/test.sh and ./GarageMac/test-window.sh with offline fixtures. Commit only intended files locally, then run ./GarageMac/release.py preview to open Garage Dev. If Garage manages publication, return its requested manifest and let it push. Otherwise follow the shared GitHub workflow for authorized draft PRs. Never publish credentials or real workspace data.

Stop for explicit merge approval. Never enable auto-merge. Production deployment requires a second explicit approval identifying the revision and target. Use ./GarageMac/release.py promote only for that deployment. It checks the recorded preview against origin/main. Do not stage a different preview on a deployment request. Report the installed revision and backup path. Do not quit Garage during a turn or activate the service.
