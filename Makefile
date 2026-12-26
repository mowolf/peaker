.PHONY: testflight

# Build the last commit on this Mac and upload it to TestFlight (docs/ci-setup.md).
testflight:
	ios/scripts/testflight.sh
