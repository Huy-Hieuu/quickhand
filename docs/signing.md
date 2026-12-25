# Signing, so that a rebuild keeps the permission

macOS remembers a permission together with a requirement that the app has to meet.

- **Ad hoc**, the default: the requirement is the hash of this one build, so every rebuild loses the permission.
- **With a certificate**: the requirement is the bundle id and that certificate, so every rebuild signed with it meets the same one.

A self-signed certificate is enough for a Mac of your own.
It costs nothing and does not have to be marked as trusted.
It does not make the app acceptable on other Macs, which takes a Developer ID.

## Once: make the certificate

1. Open Keychain Access.
2. Menu Keychain Access > Certificate Assistant > Create a Certificate.
3. Name: for example `Quickhand signing`. Identity Type: Self-Signed Root. Certificate Type: Code Signing.
4. Create. It lands in the login keychain, private key included.

The certificate assistant makes it valid for one year.
A new certificate is a new identity, so the permission has to be given again then.
"Let me override defaults" allows a longer time.

## For every build

```
echo "Quickhand signing" > signing-identity.txt
./build.sh
```

Git ignores the file.
`QUICKHAND_SIGN_IDENTITY` in the environment does the same for one build and goes first.
The first time, macOS asks whether `codesign` may use the key: choose Always Allow.
A name that is not found is an error, and the app from the last build stays as it was.

## Then: give the permission

`.build/Quickhand.app/Contents/MacOS/quickhand doctor` names the entry in System Settings and the path of the app to add.
A running engine keeps running after a build: `quickhand stop`, and the next command starts the new one.

## Rules

- No key and no certificate belongs into this repository.
- Whoever can use the key can sign a program that macOS takes for the engine, with its permissions. Keep it in your keychain only.
