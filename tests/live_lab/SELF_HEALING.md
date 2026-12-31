# Isolated local self-healing lab

From the project root, run:

    RUN_LIVE_TESTS=1 python tests/live_lab/self_healing_lab.py

The lab initializes a new temporary synthetic Git repository and executes only exact fixture source authored in the lab (no arbitrary input or model-generated source). It runs the actual test harness, exercises two-file repair, repeated and oversized candidate rollback, and proves the original tree and files are unchanged. It removes the repository and each working copy. When available it repeats the repair using the production Linux sandbox. Missing/unavailable namespace support is printed as SKIPPED, never a successful sandbox result. No real local model is configured by the lab; local-model integration is SKIPPED. The ordinary unit suite uses mock runners and never starts this live lab.
