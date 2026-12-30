# HeyDarkroom: one-page spec

*Talk to your camera in the dark. AI edits the photos.*

**What it is:** a photography helper, an iPhone app for the Sony A7 IV. You shoot, cover the lens, press the movie button and say what you want ("last two, stitch, XPan, Reala Ace"). Later the app finds those notes and does the edits.

**Success:** say "last one, XPan" in the field, plug in later, and the finished picture is waiting. One tap puts it in Photos. No computer, hotspot or FTP.

## How it works
1. **Read:** plug the camera in by USB-C as a disk and pick its folder once. The app copies only the small proxy clips first.
2. **Find notes:** a short clip that is dark from start to finish is a note. It refers to the shots just before it ("last") or just after it ("next").
3. **Listen:** speech to text on the phone, primed with your words. "Expand" always means XPan.
4. **Plan:** the sentence becomes a job: which frames, which steps, any hint ("keep the sky"). If it's unclear, the app asks you.
5. **Edit:** fetch only the frames you named, then always pick, stitch, crop, colour, grain.
6. **Final check:** see below. Accepted pictures go to Photos with their original date, name, camera details and place, and iCloud syncs them.

**Place.** A photo keeps the place it has. The Sony doesn't know where it is, so by default the app works it out from the photos and videos in Photos taken just before and just after, as far along the way between them as it was in time. Only one of them near? Its place, if it was within an hour. Nothing near enough: no place, because none is better than a wrong one. Guesses never build on guesses, go only on the picture in Photos and not into the file's camera details, and are worked out on the phone. One switch in Settings turns it off. Take a place away in Photos and it stays away.

## Notes before, after, or much later
One small language everywhere. Say how many photos, then what to do.
- **After the shots:** "merge last 3 images", "last one, XPan, keep the sky".
- **Before the shots:** "next picture, Reala film", "next two, stitch". It applies to the photos you take after the note.
- **Later, in the app:** tap one or more photos and say or type the same words. No need to say "last" or "next", since you've picked them.
- "Last two, XPan" does each of the two. Only "stitch" and "good eyes" turn several photos into one.
- "Never mind" cancels a note. If the count doesn't match the photos, the app asks.

## Closed eyes
- After reading the card, the app checks every photo with people in it using Apple's Vision, on the phone. This is not an LLM and nothing is sent anywhere.
- Photos where someone's eyes are shut are gathered in one place, already ticked for deletion, with the face shown large so you can tell at a glance.
- One tap deletes them all. Untick any it got wrong (laughing, squinting, looking down). It never deletes by itself.
- **Measured on adults:** it caught 29 of 46 closed-eye photos (63%) and wrongly flagged 1 of 48 open ones (2%, but anywhere up to 11% fits that small a test). Most photos on a real card have open eyes, so expect a fair share of the ticked ones to be fine: with 50 blinks in 1,000 photos, about 31 real ones and 19 or more mistakes. Look at each before deleting. Not tested on children.
- "Good eyes" uses the same check to pick the best frame from a group.

## The screens
- **Home:** your voice notes, already done, then every photo in a grid. Green tick: saved. Bin: deleted. Sound wave: you said something about it.
- **Photo:** tap a photo and it fills the screen. Big buttons for the shape (full, wide) and the film, each film shown on this very photo. Drag the bright strip to move the crop, or say or type what you want. "Cancel" throws the edit away.
- **Say it:** tap, say what you want ("straighten it, make the sky darker, make it square"), and it stops when you do. While it listens, "Say what to do" is the one yellow button. Your words show while it works. It adds to what's there, the buttons still work, and Undo goes back one step at a time. Or tap Type.
- **When it can't:** one line says why, with the words it heard, and the next thing you do clears it. What it looked for and didn't find (a face, a sky) isn't listed as done, and there's nothing to undo.
- **Select:** pick several, then Stitch, Best one, Edit each, Delete, or save them all unedited.
- **Your own Photos:** with no camera plugged in, the app opens on the newest 1,000 pictures in Photos. Edit or join them the same way. The edit is saved as a new picture: your original is never changed. Delete is there too, for the photo you're looking at or the ones you selected: iOS asks once for the whole batch, and they go to Recently Deleted for about 30 days. iOS asks before showing your photos, and allowing only some photos works too. The photos stay on the phone, except one you show to Gemini.
- **Look closely:** pinch, or tap twice for 100%, one dot of the photo on each dot of the screen (200% at most). It stays where you put it, and drag moves around. Change the film, go from JPG to RAW, or tap Original, and you're still looking at the same spot. The screen shows a small copy until you're close; then the real thing takes its place: the camera's file, or your edit made at full size (which is then also what gets saved, so saving is quick). A small label in the corner says "100%" once it's the real thing, and "Preview only" when it can't be had. A big join takes a while, with a small spinner, and is made a little smaller so it fits in memory; two taps go as close as it's sharp, and the label gives the true figure. Tap twice again and you're back out.
- **Just the photo:** tap once and everything else goes away; tap again and it's back.
- **Turning pages:** swipe for the next photo. An edit you haven't saved asks first. Close, and the grid is at the photo you ended on.
- **What you see is what you save:** once you tap Save, nothing you do changes that picture. If the RAW couldn't be had, a RAW that arrives later doesn't change it either.
- **How it was taken:** one small line under the photo's title, like the print on the edge of a film: "135 mm  f/1.8  1/125  ISO 100". Tap it for a small card with the camera, lens, focus, time, file, and whether Photos has a location. It warns about one thing only: a shutter speed too slow for the lens (slower than one over its length, not on phones). A joined picture has no such line.
- **JPG or RAW, your choice:** a photo with both says "RAW + JPG" in the grid. Open it and there's a small switch under the picture: **JPG | RAW**. The one that's lit is the one you're looking at, and the one your edits go on. It stays there whatever you do, so you can change your mind after choosing a film. RAW with no film is the raw developed the way Photos does it, and can be saved like any edit.
  - Until you touch the switch, a photo opens as the camera's JPG, and a film look moves it to RAW, where the looks are at their best. It doesn't do that by itself when the picture was edited or cropped (the raw would undo that; the left side then says "Edited"), or for raws that aren't Sony's.
  - Choose RAW and it can't be had (iCloud, no signal)? It says so, and never quietly uses the JPG.
  - The raw is only fetched when something needs it, and turning the page stops the download. Plug in the camera you used before and the app opens that instead.
- **Connect my camera:** says what to do on the camera and what to tap in iOS's list.
- **How it works:** the four steps and what you can say, always one tap away.
- **Sample pictures** (12 paintings, 4 coast photos) come with the test build (they aren't in git), with three example notes, so you can try everything without a camera.
- Made for one hand outdoors: big buttons at the bottom, light on black, works sideways and with large text.
- **Few words, calm look:** one line says what you did. Yellow is for the main button and for what's chosen, nothing else; one grey, one corner, one left edge. If a button needs a sentence to explain it, change the button.

## The final check
- Voice notes come up one at a time: **Keep**, **Later** or **Delete**. "Show original" compares.
- Nothing is saved or deleted until the last screen says exactly what will happen ("Save 5, delete 2") and you tap it. Leave halfway and it offers to finish with what you've done.
- **Photos is the file of record.** Each picture is saved once, at the best quality we can make.
- **Raw as far as is reasonable:** film looks start from the raw, and the raw goes into Photos with the finished edit, so you can always go back. With no raw, the edit sits on top of the camera's picture and "Revert" in Photos undoes it. If Photos ever refuses an original, the app says "Don't wipe the card yet". A stitched picture is saved as a new photo, and the frames behind it can still be saved on their own.
- For photos from the camera, "Delete" means it never goes into Photos, and there's an Undo. The camera's card is never touched; you clear that yourself.
- For photos already in Photos, "Delete" really deletes, with the raw if it has one, and with iCloud Photos on all your devices. Everything you keep is saved first. Tell iOS no and nothing is deleted.
- **When things go wrong:** pull the cable and it says so, with "Try again". If iOS stops the app halfway through a big save, what went in stays marked and the rest is still there (at worst, the one photo being saved at that moment goes in twice). Choose a wrong folder and it says so, and doesn't remember it.

## Where the work runs (iOS 27 and up)
- **On the phone first, with only what comes with iOS:** Apple's speech to text, Apple's built-in language model, face and horizon detection, Sony raw, 10-bit HEIF. The app downloads no models of its own. Everything works offline.
- **What counts as a note:** any video up to 20 to 60 seconds with your voice in it, dark or not. Other videos are listed, with a button to listen to them anyway. That happens on the phone too.
- **Who reads your notes:**
  1. Apple's two speech engines write down what you said. Plain commands that both heard the same are acted on.
  2. Anything said more freely goes to a language model, together with what was shot around the note, in order: sets of photos, pauses, other videos and notes, how the camera was held and set. So it can tell which photos "the last six or seven" or "everything since the last video" are, before the note or after it. No photos, file names, dates or places.
  3. That model is the **backup you chose in Settings** (Claude, light or heavy, or Gemini, from light to heavy in three steps, with your own key). Without one, or offline, it is Apple's own on the phone.
  4. For a join, the photos themselves settle it: the app checks which ones overlap, and leaves out shots that don't belong.
  There are no lists of mishearings in the code. If the model says it isn't sure, you get "Did you mean...?" instead of a finished picture. A note is never dropped on a guess.
  Set up a backup while questions are open and it reads those again, leaving everything else as you had it. If it can't be reached, it's tried once, not once per note.
- **How well it does with free talk (28 made-up rambling notes, `tests/rambles.tsv`):** Gemini Flash-Lite 28 of 28, under a second each. Apple's own model 11 of 28. Two real notes from the camera: both right with either.
- **How well it does (on a Mac, computer voices, ten film names):**

  | Notes right | Quiet | Noise | Wind |
  |---|---|---|---|
  | Phone alone (1,080 clips) | 52% | 44% | 21% |
  | With Gemini Flash-Lite (270 of them) | 97% | 86% | 61% |

  The phone alone asks about nearly all the rest and got 1 in 100 wrong. Gemini gets about 9 in 100 wrong, mostly in wind, and sounds sure when it does, so **look at each picture in the final check**. It takes about 1 second a note. Gemini Carbon, the heavy one, was no better on 41 hard notes, and took 5 seconds or more.
- **Odd ways of saying it:** Gemini understood "uh, take the last three and sew them together", "last three, no sorry, last four, stitch", German and Spanish. Asked to delete photos, make them brighter or not stitch, it does nothing and says so.
- **Why Apple's language model only suggests:** on 81 hard notes it got 35 right and 44 wrong. Gemini Flash-Lite got 70 right and 6 wrong.
- **Not tried yet:** Claude with a real key inside the app (in a trial outside it, Haiku got 58 of the 81 right from the words alone), and many real voices.
- **Quality wins:** what you see while choosing is a quick, screen-size version. What gets saved is made again from the full-size files, in 10-bit colour.

## Say it: open tools, and a model that picks them
- **The buttons stay as they are.** New abilities come by voice, not as more buttons.
- **The model names things, the phone finds and measures them.** "Turn it so the eyes line up" becomes "straighten, by the eyes"; where the eyes are and how far to turn is worked out on the phone. So for most things the model needs no photo, and without one it never guesses a number.
- **A few general tools, no special tricks:** light, contrast, warmth, color, and red, green and blue, each on the whole picture, a part (sky, ground, people, face, eyes, background, shadows, highlights) or a color (reds to purples), a little, normally or a lot. White balance. Straighten, by the horizon or by the eyes. Turn, by any amount, down to half a degree. Mirror. Closer, on the whole picture, a face or the eyes. Crop to a shape, and keep a part in it. And the films. There is no "red filter" tool: the model gets there with darker blues and lighter reds under a black and white film, as Ansel Adams did with glass.
- **They work on the light in the raw, before the film,** as a filter on the lens does.
- **Who picks the tools is your choice in Settings:** Apple's model on the phone (free, offline, the default) or Gemini (your key). With "Say it", Gemini gets your words, what you said before about the same photo, the last thing it answered, and the list of what's been done to it: no photo, no recording, no details. Without a signal, Apple's takes over.
- **Say it + photo:** with Gemini picked, a second button sits next to "Say it". It sends the picture on screen along with your words, so "focus on the woman on the left" or "make it artistic" isn't a guess. You choose each time by which button you press. A yellow frame and "Gemini sees this" stay on the photo from the press until it's done, and until then nothing about the photo can be changed. Leave the photo, and it stops: nothing is sent after that. It gets what you see, already cropped and edited, 1024 pixels at most, without name, date, place or camera, and a list of what you've done to it so far ("XPan, darker sky"). It can point at one thing, and the phone goes closer on it or keeps it in the crop. If Gemini can't be reached, it says so: nobody guesses instead. There's no such button for photos that aren't one finished picture yet.
- **It thinks like a photographer.** It's told to be one with forty years behind the camera: look first at what the photo is of, what the light is like and what's wrong with it, then choose a few tools. "Fix it" gets a light hand, "make it dramatic" may be seen.
- **White balance:** it points at something that should be gray or white, such as a wall or a shirt, and the phone measures the color of the light there. Without the photo, the phone goes by whatever is nearly gray. If nothing is, it says so.
- **Dodge and burn:** it points at a thing, Apple's cut-out tool finds its outline on the phone, and the light changes along that outline: brighter on the thing, darker around it. Where no outline is found, it's a soft oval. Tried on five public raw portraits and a dozen other photos: no visible edges.
- **A second look:** when it changed light, color or tilt, it gets the picture again, before and after, and checks its own work. Most of the time that's "good". If it's too much, too little or has a flaw, it puts right just that, by a small amount, three looks at most in all. It can't crop or change the film then. You see the first result right away, what it's thinking stands above the photo, and "Good as it is" stops it. The tap on "Say it + photo" covers these looks too, and nothing after them. It never gets more of the photo than you showed: if the new crop has something in it that wasn't there before, or it's now made from other shots or from a raw of another shape, there's no second look. One Undo takes back all of it. If the check fails or takes over 9 seconds, you keep what you have.
- **You can go on talking.** "A bit less of that" or "the other way" is about what you said before. It knows your last five sentences about this photo, how far each change went, and the last thing it told you, so "yes, do that" works too.
- **The conversation:** the line under the photo says what's been done. Tap it, and the whole conversation opens in place of the films: what you said, what it answered, what came of it, what it thought when it checked its work, what it couldn't do and why, and what you took back. The photo and the "Say it" buttons stay, so you can go on from there. Gemini answers in one short sentence, and you can ask it things ("what would you do with it?"). Apple's model only does what you ask, so there you read what was done. The conversation is only in memory. It's gone when you close the photo, or for a photo from your camera notes, when you quit the app at the latest. It's never saved. The short log below has what you asked for, never what it answered in its own words.
- **Which Gemini:** your words alone go to 3.5 Flash-Lite, the quickest. A photo you show goes to Helium, the next one up, which chooses better and takes 2 to 3 seconds a look. In Settings you can pick Flash-Lite, Helium or 4 Carbon for it.
- **Closer** keeps at least 1,400 pixels along the long side, or a third of a small photo. On someone who fills the photo already, the sides go and the shape changes, or nothing would happen.
- **Show it:** said without the photo, "crop in on the house" is about something only the photo can tell. Then Gemini says it can't see the house, nothing is changed, and "Show it" is right there: one tap sends the same words again, now with the photo. The same when the phone looked for a face and there was none. It never sends the photo by itself: the tap is what allows it. It gets the photo as it is on screen. If part of the request was done already, the new answer takes the place of that part. If no answer comes, nothing changes.
- **How well it sees:** 20 requests on public paintings and photos (`tests/sights.tsv`), 16 of them about one thing in the picture. With Flash-Lite it found the right one all 48 times in three runs. With Helium and the new tools it was right 15 times out of 16, and once it chose light on the horse instead of a crop. The instructions were improved with these same 20, so expect a bit less. Without the picture it can only go to the middle or to a face, so then it has to ask: of 31 sentences (`tests/things.tsv`) it knew in 91 of 93 tries whether it needed to see the photo. When you leave the look to it ("make it artistic"), it may also pick a film.
- **How well they do:** 20 new sentences, spoken by a computer voice and tried once: Gemini 18, Apple 13. Another 12 about turning, faces and crops, typed and tried once: Gemini 12, Apple 7. On the 86 now in `tests/edits.tsv`, typed, now that it also answers in a sentence: Flash-Lite 86, three times in a row, and Helium 85. On an earlier 78 of them Apple got 65. All 19 in `tests/followups.tsv`, such as "not that much" and "yes, do that", were right with both. Checking its own work, on 15 edits that were good, too much or too little (`tests/checks.tsv`), Helium judged 13 right and Flash-Lite 9. The instructions were improved with those same 78, so new sentences will do a bit worse. Apple's is good with plain requests, and wrong with a straight face on looser ones ("the snow looks blue, fix that"). That's what Undo is for. It never puts on a film you didn't name.
- **The sky** is found by Apple's own cut-out on the phone, also under heavy clouds, or by brightness between branches. No sky or no people in the picture? It says so and leaves that part alone.
- **Straighten** goes by the horizon or long straight edges. If it finds neither, it says so. When you showed the photo, Gemini then turns it by eye on its second look. On ten pictures tilted by 2 to 4 degrees the phone found nothing to go by in four. Gemini then turned three of those: one came out within a degree, two got better but stayed 1.5 and 2.5 off. The fourth it took for level. By the eyes, it comes within about half a degree on portraits (21 from the Face Research Lab London Set, checked against the pupils). In tight close-ups with the forehead or chin cut off, also on their side, 127 of 144 came within 3 degrees, and those were 0.8 off on average. The other 17 were further off or not found.
- **Not tried yet:** a real voice, outdoors, on the phone. The simulator can't turn speech into words.

## The edits
- **XPan:** full width, 65:24. The app places the strip using your hint, then faces, then whatever stands out most, all on the phone. You can drag it up or down in review.
- **Good eyes:** drops closed eyes and blur, then ranks the rest by face quality. You see the top three and can switch.
- **Film looks:** five to choose from: natural, vivid, muted, gritty, black and white. Behind them are ten Fuji films, because several look nearly the same: natural is Reala Ace (or Provia, Astia), vivid is Velvia (or our own Kodachrome, Ektachrome, Ektar), muted is Classic Chrome (or Pro Neg Std, Eterna), gritty is Classic Neg (or Bleach Bypass), black and white is Acros (or our own Acros Red, Tri-X, HP5). Tap a chosen look again and the films like it open as small previews of this very photo, each marked with whose film it's modeled on, in the colours of the film box: Fujifilm, Kodak or Ilford. It's our own lettering, not their logos. Or say any film by name. The Fuji ones use Fuji's own tables on the raw file, with light grain. The tables can't come with the app, so you download them once and import them. If a photo has no raw, the look is estimated from the camera's own picture, and the app says so.
- **The three Kodak films are our own impression**, not Kodak's numbers: as far as we know Kodak never published tables, and the ones people share come with licences we can't use. Each is one of Fuji's tables, reshaped by what the film is known for. Kodachrome: warm, rich reds, quiet greens. Ektachrome: clean and cool. Ektar: loud and sunny.
- **Black and white:** four that you can tell apart at a glance. Acros: smooth and fine. Acros Red: as with a red filter on the lens, blue skies go dark and red things light. Tri-X: deep blacks, bright whites, more grain. HP5: soft, open shadows. The last three are our own impression. They work on the light before Fuji's Acros table turns it grey, which is where a filter works on real film. Delta 3200 looked almost like HP5, and Ortho like Tri-X unless something was red, so they were left out.
- **Not imitated yet:** grain that differs between the colour films, the red glow around bright lights (halation), and Fuji's Colour Chrome effect.
- **Size of a job:** assume no single operation touches more than 20 to 30 photos. Don't build or tune for more.
- **Stitch:** 2 to 24 photos, in a row or a grid. OpenCV works out how they line up; the app does the joining itself, in 16-bit. If the join isn't perfect it says so and you decide; if it's hopeless it says why, and you get the separate photos back. Two real hand-held grids of 13 and 14 photos at 135 mm come out well. Works best with about a third of overlap. On 8 real public sets, 5 came out good and 3 were refused with a reason. In very wide sweeps (over 90 degrees), level lines such as rooflines curve, as in any panorama.
- **What went wrong while shooting:** a join is always made as you asked, and then says what it noticed: which photos are blurry (with the shutter speed that would have been safe for that lens), and where the focus changed. Blur is found by comparing photos that show the same spot, at full size even for the preview. Focus comes from the camera's own record in Sony files, and from the pictures when there is none. It's all measured on the phone: no photo is sent anywhere. It can't tell what the subject was, and a blurry photo that no other one overlaps goes unnoticed.

## Rules
- Never change originals. Never delete one by itself or from a voice note: only when you tap Delete, and then iOS asks too.
- **No LLM looks at a photo unless you explicitly allow it.** All normal image work happens on the phone without one. The only way is "Say it + photo" or "Show it": you press it for one picture and one request, you see exactly what is sent, up to two more looks at what became of it included, and nothing remembers it for the next time.
- **No generative AI on images.** Only cropping, straightening, stitching, light and color, colour tables and grain.
- Nothing leaves the phone unless you choose so in Settings. With Gemini chosen, "Say it" sends the words you said about this photo, the last thing it answered, and the list of what's been done to it, and "Say it + photo" and "Show it" send the picture on screen too, before and after the edit. The recording is deleted as soon as it's in words. With a backup chosen for camera notes, notes that aren't plain commands are sent: the words to Claude, or the words and sound to Gemini, with the words of other dark videos next to them and the times and camera settings of the photos around them. Never a photo, not even the clip's own picture. A note you type yourself is sent the same way. Every short, dark video counts as a note. A bright one is only sent if the phone's own model takes it for a note, and until then its words aren't sent along with other notes either. On a free Gemini key Google may read what it gets, photos you show it too, and use it to improve its products; on a paid one it doesn't. You bring your own API key: paste it, or fill it in from Apple's Passwords app. It's kept in the phone's Keychain. Never in the code, the app file or GitHub, and there is no server of ours. Anthropic keeps what is sent to Opus 5.6 for 30 days.
- The app keeps a short log on the phone to find out why an edit came out wrong: what you asked for on screen, which model understood it and what it answered (also what it pointed at, or would have to see, such as "the woman on the left"), which button you pressed, for how long it listened and whether it heard a voice, what was measured, what was changed, and whether you undid, saved or closed it. Each line has its date and time. Never a photo or its name or place, what's said on a clip, or a key. With Debug on in Settings, both Gemini and Apple are asked each time (so what you say about a photo, Gemini's last answer and what's been done to it go to Google even with Apple picked, if there's a key; the picture only when you show it, and then only Gemini is asked), and the log has what each said. The conversation then also shows, for each look it took, the picture it saw, which tools it used and how long it took. What it says or thinks of the photo is only on screen, never in the log. Two more small files stay there: how long things took, and what was found on the last card, with file names but never what's said. The app never sends any of them anywhere. Only a Mac you paired the phone with can read them.
- Every note is logged, so running twice doesn't make duplicates.

## Build order
1. List the notes as correct jobs, using a test folder on a Mac.
2. "Last one, XPan" lands in Photos. **This is version 1.**
3. Fuji looks, then good eyes, then stitching.
4. Raws that are already in Photos. Done.

**Not in version 1:** Wi-Fi transfer, FTP, processing on a Mac, video editing.

## What it needs
- **The camera:** USB set to Image Transfer (MSC), not MTP.
- **Fuji's colour tables:** they can't come with the app. Download them from Fujifilm, put the folder on the phone, then ••• > Film looks and pick it. Once only.
- **One phone:** built and tested for an iPhone 18 Pro Max.
- **An Apple account** signed in to Xcode, then `scripts/phone.sh <TEAM> <APP ID>`, with an app ID of your own.

## Decided
- Open source, no service behind it. Everyone brings their own key, or uses Apple's model for free.
- The name is HeyDarkroom. App ID: `ai.chbird.heydarkroom`.
- Import is by USB cable.
- iOS 27 minimum. On the phone first, Claude or Google when they do a better job.
- LLMs see photos only with your explicit OK. No generative AI on images.
