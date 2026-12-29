import XCTest
import CryptoKit
@testable import ItsytvCore

final class PairVerifyTests: XCTestCase {

    private func makeCredentials() -> HAPCredentials {
        let signingKey = Curve25519.Signing.PrivateKey()
        return HAPCredentials(
            clientLTSK: signingKey.rawRepresentation,
            clientLTPK: signingKey.publicKey.rawRepresentation,
            clientID: "test-client-id",
            serverLTPK: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
            serverID: "test-server-id"
        )
    }

    // MARK: - M1 frame structure

    func testStartVerifyProducesValidFrame() {
        let creds = makeCredentials()
        let verify = PairVerify(credentials: creds)
        let frame = verify.startVerify()

        XCTAssertEqual(frame.type, .pairVerifyStart)
        XCTAssertFalse(frame.payload.isEmpty)
    }

    func testStartVerifyContainsTLVWithSeqAndPublicKey() throws {
        let creds = makeCredentials()
        let verify = PairVerify(credentials: creds)
        let frame = verify.startVerify()

        // Payload is OPACK-wrapped
        let opack = try OPACK.unpack(frame.payload)
        let pd = try XCTUnwrap(opack["_pd"]?.dataValue)
        let tlv = TLV8.decode(pd)

        let seqNo = TLV8.find(.seqNo, in: tlv)
        XCTAssertEqual(seqNo, Data([0x01]))

        let pubKey = TLV8.find(.publicKey, in: tlv)
        XCTAssertNotNil(pubKey)
        XCTAssertEqual(pubKey?.count, 32) // Curve25519 public key
    }

    func testStartVerifyIncludesAuthType() throws {
        let creds = makeCredentials()
        let verify = PairVerify(credentials: creds)
        let frame = verify.startVerify()

        let opack = try OPACK.unpack(frame.payload)
        let auTy = opack["_auTy"]?.intValue
        XCTAssertEqual(auTy, 4)
    }

    // MARK: - Transport keys

    func testDeriveTransportKeysReturnsNilWithoutM2() {
        let creds = makeCredentials()
        let verify = PairVerify(credentials: creds)
        _ = verify.startVerify()

        // Without processing M2, there's no shared secret
        let keys = verify.deriveTransportKeys()
        XCTAssertNil(keys)
    }

    // MARK: - Each call produces unique ephemeral key

    func testEachInstanceUsesUniqueEphemeralKey() throws {
        let creds = makeCredentials()
        let verify1 = PairVerify(credentials: creds)
        let verify2 = PairVerify(credentials: creds)

        let frame1 = verify1.startVerify()
        let frame2 = verify2.startVerify()

        let opack1 = try OPACK.unpack(frame1.payload)
        let opack2 = try OPACK.unpack(frame2.payload)
        let pk1 = opack1["_pd"]?.dataValue.flatMap { TLV8.find(.publicKey, in: TLV8.decode($0)) }
        let pk2 = opack2["_pd"]?.dataValue.flatMap { TLV8.find(.publicKey, in: TLV8.decode($0)) }

        XCTAssertNotEqual(pk1, pk2)
    }

    // MARK: - M4 verification

    func testVerifyM4SucceedsWithoutErrorTLV() throws {
        let verify = PairVerify(credentials: makeCredentials())
        let tlv = TLV8.encode([(.seqNo, Data([0x04]))])
        let frame = CompanionFrame(
            type: .pairVerifyNext,
            payload: OPACK.pack(.dictionary([("_pd", .data(tlv))]))
        )

        XCTAssertNoThrow(try verify.verifyM4(frame))
    }

    func testVerifyM4ThrowsServerErrorWhenAuthRejected() {
        let verify = PairVerify(credentials: makeCredentials())
        let tlv = TLV8.encode([
            (.seqNo, Data([0x04])),
            (.error, Data([0x02])),
        ])
        let frame = CompanionFrame(
            type: .pairVerifyNext,
            payload: OPACK.pack(.dictionary([("_pd", .data(tlv))]))
        )

        XCTAssertThrowsError(try verify.verifyM4(frame)) { error in
            guard case PairVerify.Error.serverError(let code) = error else {
                return XCTFail("Expected serverError, got \(error)")
            }
            XCTAssertEqual(code, 2)
            XCTAssertFalse(error.localizedDescription.contains("Wrong PIN"))
        }
    }

    func testVerifyM4ThrowsInvalidServerResponseWhenMissingPayloadData() {
        let verify = PairVerify(credentials: makeCredentials())
        let frame = CompanionFrame(
            type: .pairVerifyNext,
            payload: OPACK.pack(.dictionary([]))
        )

        XCTAssertThrowsError(try verify.verifyM4(frame)) { error in
            guard case PairVerify.Error.invalidServerResponse = error else {
                return XCTFail("Expected invalidServerResponse, got \(error)")
            }
        }
    }

    // MARK: - M2 signature & serverID verification

    private func makeSignedM2Frame(
        clientEphemeralPK: Data,
        serverSigningKey: Curve25519.Signing.PrivateKey,
        serverID: String
    ) throws -> CompanionFrame {
        let serverEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let clientPK = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientEphemeralPK)
        let shared = try serverEphemeral.sharedSecretFromKeyAgreement(with: clientPK)
        let sessionKey = CryptoHelpers.hkdfFromShared(
            shared,
            salt: "Pair-Verify-Encrypt-Salt",
            info: "Pair-Verify-Encrypt-Info"
        )

        let serverIDData = Data(serverID.utf8)
        var serverInfo = Data()
        serverInfo.append(serverEphemeral.publicKey.rawRepresentation)
        serverInfo.append(serverIDData)
        serverInfo.append(clientEphemeralPK)
        let signature = try serverSigningKey.signature(for: serverInfo)

        let innerTLV = TLV8.encode([
            (.identifier, serverIDData),
            (.signature, Data(signature)),
        ])
        let nonce = CryptoHelpers.padNonce("PV-Msg02")
        let sealed = try ChaChaPoly.seal(innerTLV, using: SymmetricKey(data: sessionKey), nonce: nonce)
        let encrypted = Data(sealed.ciphertext) + Data(sealed.tag)

        let outerTLV = TLV8.encode([
            (.seqNo, Data([0x02])),
            (.publicKey, serverEphemeral.publicKey.rawRepresentation),
            (.encryptedData, encrypted),
        ])
        return CompanionFrame(
            type: .pairVerifyNext,
            payload: OPACK.pack(.dictionary([("_pd", .data(outerTLV))]))
        )
    }

    func testProcessAndProveSucceedsWhenServerIDRotatesWithValidSignature() throws {
        let clientKey = Curve25519.Signing.PrivateKey()
        let serverKey = Curve25519.Signing.PrivateKey()
        let creds = HAPCredentials(
            clientLTSK: clientKey.rawRepresentation,
            clientLTPK: clientKey.publicKey.rawRepresentation,
            clientID: "test-client-id",
            serverLTPK: serverKey.publicKey.rawRepresentation,
            serverID: "original-server-id"
        )

        let verify = PairVerify(credentials: creds)
        let m1 = verify.startVerify()
        let m1Opack = try OPACK.unpack(m1.payload)
        let clientPK = try XCTUnwrap(m1Opack["_pd"]?.dataValue.flatMap { TLV8.find(.publicKey, in: TLV8.decode($0)) })

        let m2 = try makeSignedM2Frame(
            clientEphemeralPK: clientPK,
            serverSigningKey: serverKey,
            serverID: "rotated-server-id"
        )

        let m3 = try verify.processAndProve(m2Frame: m2)
        XCTAssertEqual(m3.type, .pairVerifyNext)
        XCTAssertNotNil(verify.deriveTransportKeys())
    }

    func testProcessAndProveThrowsIdentityMismatchForDifferentServerKeyAndID() throws {
        let clientKey = Curve25519.Signing.PrivateKey()
        let pairedServerKey = Curve25519.Signing.PrivateKey()
        let otherServerKey = Curve25519.Signing.PrivateKey()
        let creds = HAPCredentials(
            clientLTSK: clientKey.rawRepresentation,
            clientLTPK: clientKey.publicKey.rawRepresentation,
            clientID: "test-client-id",
            serverLTPK: pairedServerKey.publicKey.rawRepresentation,
            serverID: "paired-server-id"
        )

        let verify = PairVerify(credentials: creds)
        let m1 = verify.startVerify()
        let m1Opack = try OPACK.unpack(m1.payload)
        let clientPK = try XCTUnwrap(m1Opack["_pd"]?.dataValue.flatMap { TLV8.find(.publicKey, in: TLV8.decode($0)) })

        let m2 = try makeSignedM2Frame(
            clientEphemeralPK: clientPK,
            serverSigningKey: otherServerKey,
            serverID: "other-server-id"
        )

        XCTAssertThrowsError(try verify.processAndProve(m2Frame: m2)) { error in
            guard case PairVerify.Error.identityMismatch = error else {
                return XCTFail("Expected identityMismatch, got \(error)")
            }
        }
    }

    func testProcessAndProveThrowsVerificationFailedForWrongKeySameServerID() throws {
        let clientKey = Curve25519.Signing.PrivateKey()
        let pairedServerKey = Curve25519.Signing.PrivateKey()
        let wrongServerKey = Curve25519.Signing.PrivateKey()
        let creds = HAPCredentials(
            clientLTSK: clientKey.rawRepresentation,
            clientLTPK: clientKey.publicKey.rawRepresentation,
            clientID: "test-client-id",
            serverLTPK: pairedServerKey.publicKey.rawRepresentation,
            serverID: "same-server-id"
        )

        let verify = PairVerify(credentials: creds)
        let m1 = verify.startVerify()
        let m1Opack = try OPACK.unpack(m1.payload)
        let clientPK = try XCTUnwrap(m1Opack["_pd"]?.dataValue.flatMap { TLV8.find(.publicKey, in: TLV8.decode($0)) })

        let m2 = try makeSignedM2Frame(
            clientEphemeralPK: clientPK,
            serverSigningKey: wrongServerKey,
            serverID: "same-server-id"
        )

        XCTAssertThrowsError(try verify.processAndProve(m2Frame: m2)) { error in
            guard case PairVerify.Error.verificationFailed = error else {
                return XCTFail("Expected verificationFailed, got \(error)")
            }
        }
    }
}
