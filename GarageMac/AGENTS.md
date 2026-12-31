# Garage for Mac

For a requested native feature, work on this GarageMac checkout's current branch. Keep unrelated edits intact. Run ./test.sh, commit only the intended changes locally and run ./release.py preview to build and open the offline Garage Dev app. Report the preview revision. Fixes go in the same chat and require a fresh preview. Do not deploy during development.

When the user explicitly says “Promote Garage Dev to production” or equivalent, run ./release.py promote. It selects the most recently recorded preview even from a new Garage for Mac chat. Do not build another preview or substitute the current chat's HEAD. If a check fails, report it and preserve the preview. Request normal sandbox approval if the script needs shared checkout, process or GUI access. Never change permission settings to run a release.

Report the installed revision and backup path. Do not quit Garage during a turn. The installed app handles restart after active Codex turns finish. Never push, activate the service, or change credentials as part of a Mac release. See DEVELOPMENT.md.
