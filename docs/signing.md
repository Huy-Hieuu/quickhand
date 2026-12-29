# Signing, so that a rebuild keeps the permission

macOS remembers a permission together with a requirement that the app has to meet.

- **Ad hoc**, the default: the requirement is the hash of this one build, so every rebuild loses the permission.
- **With a certificate**: the requirement is the bundle id and that certificate, so every rebuild signed with it meets the same one.

A self-signed certificate is enough for a Mac of your own.
It costs nothing and does not have to be marked as trusted.
It does not make the app acceptable on other Macs, which takes a Developer ID.

## Once: make the certificate

```
./make-certificate.sh
```

It makes a self-signed certificate called `Quickhand signing`, good for 10 years, in your login keychain, and writes the name into `signing-identity.txt`, which git ignores.
Run again it makes nothing, because a second certificate would be another identity.
By hand it is Keychain Access > Certificate Assistant > Create a Certificate, with Identity Type "Self-Signed Root" and Certificate Type "Code Signing".

## For every build

```
./install.sh
```

It builds, signs, and puts the app into `~/Applications/Quickhand.app`.
The first time, macOS asks whether `codesign` may use the key: choose Always Allow.
It says whether the signature is the same as that of the app that was there, and then the permission stays.
`./build.sh` alone only makes `.build/Quickhand.app`.
`QUICKHAND_SIGN_IDENTITY` in the environment names another certificate for one build.
A name that is not found is an error, and the app from the last build stays as it was.

Tried on macOS 26.4.1 in a throwaway keychain: two different builds had the same requirement, the bundle id and the hash of the certificate.

## Then: give the permission

System Settings > Privacy & Security > Accessibility > + > `~/Applications/Quickhand.app`, once.
`~/Applications/Quickhand.app/Contents/MacOS/quickhand doctor` says what is still missing.

## Rules

- No key and no certificate belongs into this repository.
- Whoever can use the key can sign a program that macOS takes for the engine, with its permissions. Keep it in your keychain only.
