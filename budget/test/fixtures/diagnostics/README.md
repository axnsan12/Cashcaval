# Diagnostics test fixtures

`TEST-ONLY-private.pem` is a throwaway X25519 key made for the tests. It is not the developers' key
and protects nothing: the real private key never enters this repository.

`test-envelope.ccdg` is a bundle that the Dart code encrypted to the matching public key. The tests
open it with Dart, and with `scripts/decrypt_diagnostics.py` when Python and `cryptography` are
installed. To write it again, run
`WRITE_DIAGNOSTICS_FIXTURE=1 flutter test test/diagnostics_envelope_test.dart`.
