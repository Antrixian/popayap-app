import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:pointycastle/asn1.dart';

/// The identity of this device: a P-256 key pair and a self-signed
/// TLS certificate. The device ID is the SHA-256 fingerprint of the
/// certificate (DER), in lowercase hex.
class DeviceIdentity {
  DeviceIdentity({required this.certificatePem, required this.privateKeyPem})
      : fingerprint = fingerprintOfPem(certificatePem);

  final String certificatePem;
  final String privateKeyPem;
  final String fingerprint;

  /// A short form of the fingerprint for display.
  String get shortId => fingerprint.substring(0, 8);

  /// Makes a new key pair and certificate.
  static DeviceIdentity generate() {
    final pair = CryptoUtils.generateEcKeyPair();
    final priv = pair.privateKey as ECPrivateKey;
    final pub = pair.publicKey as ECPublicKey;
    final csr = X509Utils.generateEccCsrPem({'CN': 'popayap-device'}, priv, pub);
    final cert = X509Utils.generateSelfSignedCertificate(priv, csr, 36500);
    return DeviceIdentity(
      certificatePem: cert,
      privateKeyPem: CryptoUtils.encodeEcPrivateKeyToPem(priv),
    );
  }

  /// Loads the identity from [dir], or makes and saves a new one.
  static Future<DeviceIdentity> loadOrCreate(Directory dir) async {
    final certFile = File(p.join(dir.path, 'device_cert.pem'));
    final keyFile = File(p.join(dir.path, 'device_key.pem'));
    if (await certFile.exists() && await keyFile.exists()) {
      return DeviceIdentity(
        certificatePem: await certFile.readAsString(),
        privateKeyPem: await keyFile.readAsString(),
      );
    }
    final id = generate();
    await dir.create(recursive: true);
    await certFile.writeAsString(id.certificatePem, flush: true);
    await keyFile.writeAsString(id.privateKeyPem, flush: true);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['600', keyFile.path]);
    }
    return id;
  }

  /// A TLS context that presents this device's certificate.
  SecurityContext securityContext() {
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(certificatePem));
    ctx.usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return ctx;
  }

  ECPrivateKey get _privateKey => CryptoUtils.ecPrivateKeyFromPem(privateKeyPem);

  /// Signs [data] with this device's private key (ECDSA P-256, SHA-256).
  String sign(List<int> data) => CryptoUtils.ecSignatureToBase64(
      CryptoUtils.ecSign(_privateKey, Uint8List.fromList(data),
          algorithmName: 'SHA-256/ECDSA'));

  /// Checks a signature made by the owner of [certificatePem].
  static bool verify(String certificatePem, List<int> data, String signatureB64) {
    try {
      final key = publicKeyOfCertificate(certificatePem);
      return CryptoUtils.ecVerify(key, Uint8List.fromList(data),
          CryptoUtils.ecSignatureFromBase64(signatureB64),
          algorithm: 'SHA-256/ECDSA');
    } catch (_) {
      return false;
    }
  }

  /// Reads the EC public key from a certificate (PEM).
  static ECPublicKey publicKeyOfCertificate(String certificatePem) {
    final der = CryptoUtils.getBytesFromPEMString(certificatePem);
    final cert = ASN1Parser(der).nextObject() as ASN1Sequence;
    final tbs = cert.elements![0] as ASN1Sequence;
    final els = tbs.elements!;
    // TBSCertificate: [0] version (optional), serial, signature, issuer,
    // validity, subject, subjectPublicKeyInfo.
    final hasVersion = els[0].tag == 0xA0;
    final spki = els[hasVersion ? 6 : 5];
    return CryptoUtils.ecPublicKeyFromDerBytes(spki.encodedBytes!);
  }

  static String fingerprintOfDer(List<int> der) =>
      crypto.sha256.convert(der).toString();

  static String fingerprintOfPem(String pem) =>
      fingerprintOfDer(CryptoUtils.getBytesFromPEMString(pem));
}

/// The 6-digit pairing code. Both devices compute it from both
/// fingerprints. A device in the middle changes one fingerprint, so
/// the two screens show different codes.
String pairingCode(String fingerprintA, String fingerprintB) {
  final sorted = [fingerprintA, fingerprintB]..sort();
  final digest =
      crypto.sha256.convert(utf8.encode('popayap-pair-v1|${sorted.join('|')}'));
  final b = digest.bytes;
  final n = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7fffffff;
  return (n % 1000000).toString().padLeft(6, '0');
}
