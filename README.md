# HeyDarkroom

*Talk to your camera in the dark.*

An iPhone app for photographers. Take your pictures, then record a short video saying what you want: "last two, stitch, XPan". Later, plug the camera into the phone. The app finds your voice notes, does the edits, and saves what you keep to Apple Photos.

It works without a camera too. Open any photo, tap **Say it**, and talk: "straighten it, make the sky darker, make it square."

Built for one person, one camera (Sony A7 IV) and one phone (iPhone 18 Pro Max). It may work on others. There is no service behind it and no support. [SPEC.md](SPEC.md) says how it all works, and how well.

## Your photos stay on your phone, unless you show one
Apple's own speech and language models do the listening, on the phone, for free. The app sends a photo to nobody, with one exception: if you picked Gemini and tap **Say it + photo** or **Show it**, the picture on screen goes to Google with your words, that one time, and then what became of it, so Gemini can check its own work. They're small copies without a name, date or place. A yellow frame shows while it does. What you save goes to Apple Photos, and from there to your iCloud if you use it. A short log of what you asked for stays on the phone too.

## Bring your own key, if you want one
Gemini understands looser sentences than Apple's model does. Claude or Gemini can also help with camera notes that aren't clear. Both are off until you choose them in Settings and add your own key. Paste it, or fill it in from Apple's Passwords app. It's kept in the phone's Keychain. What each company gets is written next to the choice. On a free Gemini key, Google may read what it gets, photos you show it too. No key comes with the app.

## Put it on your phone
You need a Mac with Xcode 27, an iPhone with iOS 27, and an Apple account signed in to Xcode. With a free account the app stops after 7 days, until you run this again.

```
scripts/phone.sh <TEAM> <APP ID>
```

TEAM is your 10-letter team ID. APP ID is a name of your own, such as `com.example.heydarkroom`.

The tests run with `swift test`, and need `ffmpeg` (`brew install ffmpeg`). Some need sample photos that aren't in here, and are skipped.

## Film looks
The film looks start from Fujifilm's own color tables, which can't be shared here. Download them from Fujifilm (its own terms apply), put the folder on your phone, and pick it once under ••• > Film looks. The Kodak and Ilford looks are our own impressions.

Fujifilm, Kodak, Ilford, Hasselblad, Sony and their film and camera names belong to their owners. This project has nothing to do with any of them.

## License
[MIT](LICENSE). Borrowed parts keep their own licenses, listed in [THIRD-PARTY.md](THIRD-PARTY.md).

## Thanks
[OpenCV](https://opencv.org) (Apache 2.0) works out how photos line up, through [opencv-spm](https://github.com/yeatse/opencv-spm). The film grain uses pcg4d, by Mark Jarzynski and Marc Olano (MIT). Their license texts are in [THIRD-PARTY.md](THIRD-PARTY.md).
