# Bank-switch host contracts

These isolated tests cover logical bank leases, synthetic weight and output references, window staging, and the emitted V73 handshake predicates. They do not execute a device, map DSP memory, or establish overlap or model throughput.

The source is the bank-switch experiment at `ba2b64a99133acab123d6390d5ae465e78876ace`. The host-only window and output verification functions were separated from the device orchestration. The original device experiment and stopped receipt remain on `bank-switch` at `ad91124dbb2f642ef12dc0470f3223730e366fe9`. Its first overlap attempt stopped without an acknowledgement or verified second-bank output. The predicate repair was checked on the host only.

Device qualification remains blocked. The original startup path expands an existing prohibited C runtime binding to another caller. No compliant, device-verified replacement for configuring the FastRPC search path has been established. This change does not include the device runner or modify the existing binding or source-policy checks.

Run the six `Test-BankSwitch*.ps1` scripts in this directory with PowerShell 7.7 and PSC available beside PowerML or through `POWERML_PSC`. The handshake test emits and inspects a V73 ELF with PSC and rejects two predicate mutations. It does not execute the emitted instructions. The CI job pins PSC to `5fbc75ed1c36df97d82cbd38c33d472a4b1ef828` for this qualification.
