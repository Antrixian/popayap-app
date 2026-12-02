/// Public half of the key that signs PopaYap releases (ECDSA P-256).
/// The owner keeps the private half; CI signs SHA256SUMS.txt with it
/// (repo secret POPAYAP_SIGNING_KEY), and the updater refuses releases
/// without a valid signature.
const releaseSigningKeyPem = '''
PLACEHOLDER
''';
