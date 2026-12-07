# Shutterlink support

Shutterlink (Shutterlink Remote on the App Store) is a remote for Wi-Fi cameras on iPhone, iPad and Apple Watch, published by Apexmerce Solutions Private Limited.

## Contact

- **Email:** [isaacsolomon211@gmail.com](mailto:isaacsolomon211@gmail.com)
- **GitHub:** [open an issue](https://github.com/Isaacsol211/Pen-F-app/issues)

We usually reply within a few days.

When something goes wrong with a camera, these help us most:

- your camera model and its firmware version
- your iPhone or iPad model and iOS version
- what you tapped and what happened
- the camera log: while connected, tap ⋯ ▸ Request log ▸ Copy log, then paste it into your message

## If the app can't find your camera

1. Turn on the camera's Wi-Fi for smartphone connection (for example Connection to Smartphone on an Olympus PEN-F).
2. On your iPhone or iPad, open Settings ▸ Wi-Fi and join the camera's network. iOS may say the network has no internet; stay on it anyway.
3. Check that Local Network is on for Shutterlink in Settings ▸ Privacy & Security ▸ Local Network. If it's on and the app still says iOS is blocking Local Network access, delete any other copy of Shutterlink on the iPhone or iPad (an older test build), restart it, and try again.
4. Open Shutterlink and tap Connect. Leave the brand on Automatic, or pick your camera's brand if Automatic doesn't find it.

Keep Shutterlink open on your iPhone while you shoot, including when you use the Apple Watch.

## Cameras

Shutterlink works with Olympus and OM System cameras with Wi-Fi remote shooting, Panasonic LUMIX cameras with Remote Shooting & View, Nikon Z bodies and DSLRs with Wi-Fi, Canon EOS bodies with CCAPI, and Sony bodies with Smart Remote Control (up to about 2019). What you can control depends on what each camera allows over Wi-Fi. If something doesn't work with your camera, please tell us.

### Canon: HTTPS and login must be off

Canon cameras only let other apps in through CCAPI, which has to be activated once per camera with Canon's free CCAPI tool. Shutterlink talks to CCAPI over plain HTTP without a login, so in the camera's CCAPI settings turn off **HTTPS** and **user authentication**.

With those off, anyone who joins the camera's own Wi-Fi network can control the camera while its CCAPI connection is on. Keep the camera's Wi-Fi protected with a password, and turn the CCAPI connection off when you've finished shooting.

## Privacy

Shutterlink doesn't collect any data. See the [privacy policy](PRIVACY.md).

Shutterlink isn't affiliated with or endorsed by OM Digital Solutions, Olympus, Panasonic, Nikon, Canon or Sony.
