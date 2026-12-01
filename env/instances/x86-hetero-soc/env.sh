# Per-instance environment, sourced by scripts/instance-run.sh.
export RHETSIM_INSTANCE="x86-hetero-soc"

# Uncomment to force a specific host bzImage for the x86 KVM backend:
# export RHETSIM_X86_KERNEL="/boot/vmlinuz-$(uname -r)"

# Extra simulator arguments (word-split by instance-run.sh):
# export RHETSIM_ARGS="--time 200000000000"
