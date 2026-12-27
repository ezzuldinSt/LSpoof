<div align="center">

<img src="assets/readme/banner.svg" alt="LSpoof: set your iOS app's location to anywhere" width="100%">

<br>

<a href="https://github.com/ezzuldinSt/LSpoof/releases/latest"><img alt="Release 1.6.0" src="assets/readme/badges/release.svg"></a>
<img alt="iOS 16 or later" src="assets/readme/badges/ios.svg">
<img alt="arm64" src="assets/readme/badges/arch.svg">
<a href="https://github.com/ezzuldinSt/LSpoof/releases"><img alt="Downloads" src="assets/readme/badges/downloads.svg"></a>

<h3>Choose where a sideloaded iOS app thinks you are.</h3>

Hold one spot, play a route on foot, by bike or by car, and keep the places you use one swipe away,<br>all from a picker that floats inside the app.

<a href="https://github.com/ezzuldinSt/LSpoof/releases/latest/download/LocationSpoofer.dylib"><img alt="Download LocationSpoofer.dylib" src="assets/readme/badges/download.svg"></a>

[**Get started**](#-get-started) &nbsp;·&nbsp; [**Guides**](#-guides) &nbsp;·&nbsp; [**How it works**](#-how-it-works) &nbsp;·&nbsp; [**FAQ**](#-faq) &nbsp;·&nbsp; [**Build**](#-build-from-source)

</div>

<br>

> [!TIP]
> **New in 1.6:** **Jog** and **Run**, a **speed that varies** like a person's, **direct paths you can draw on the map** (indoors too), a **wait of its own for each stop** such as a gate, **miles and mph**, and one-tap **My real location** and **Applied location** when you choose a place. **Real roads** drive at the speed limits, stop at red lights and stop signs, lose the signal in tunnels and follow the current traffic, and **Record** keeps the route you really took. A stop can be a **parking garage** to drive up in, a **drive-thru** or a **gate**, and a **joystick** on the screen, or a real **game controller**, moves the location by hand.

## ✨ What it does

<table>
<tr>
<td width="33%" valign="top">

### 📍 Hold any spot
Search, tap the map, type coordinates or paste a map link. The app sees you there until you turn it off.

</td>
<td width="33%" valign="top">

### 🗺️ Routes with stops
Up to 10 stops. Walk, run, bike or drive, follow the streets or draw your own line, drive up in a parking garage, and give each leg its own way.

</td>
<td width="33%" valign="top">

### 🎢 Motion that looks real
Smooth speed-ups, braking for corners and stops, a pace that varies, and drives that keep to speed limits, red lights and traffic.

</td>
</tr>
<tr>
<td valign="top">

### 🔗 Map links, both ways
Paste places and directions from Apple Maps, Google Maps or Waze. Share a route back to any of them.

</td>
<td valign="top">

### 📁 GPX, TCX and FIT
Record where you really go, replay a trip at its own pace, or export a route for Garmin and Strava.

</td>
<td valign="top">

### ⏰ Schedules
Start a spot or a route later, turn it off at a set time, and repeat it every day.

</td>
</tr>
<tr>
<td valign="top">

### ⭐ Saved places and routes
Up to 50 of each, with swipe actions, a map preview and Undo.

</td>
<td valign="top">

### 🔁 Picks up where it stopped
If the app closes mid-route, **Resume route** carries on from the last checkpoint.

</td>
<td valign="top">

### 🕹️ Joystick and controller
Push a stick on the screen, or a real game controller, to walk or drive the location anywhere. A held spot can also wander a little by itself, like a real GPS fix.

</td>
</tr>
</table>

<br>

## 🚀 Get started

LSpoof is a dylib you add to an app's IPA. It only changes what **that one app** sees, on your own device. It needs an **arm64 iPhone or iPad on iOS 16 or later**.

> [!IMPORTANT]
> The IPA must be **decrypted**. App Store apps are encrypted, and an encrypted IPA installs but crashes or won't open once it's re-signed. Decrypt a copy from your own device with a decryption tool, or use one you already have the rights to.

The steps below use **Google Maps**, which reads your location the way LSpoof covers. It's the app every release is tested in.

| | Step | How |
|:-:|---|---|
| **1** | **Download** | Get [`LocationSpoofer.dylib`](https://github.com/ezzuldinSt/LSpoof/releases/latest/download/LocationSpoofer.dylib) and `SHA256SUMS` from the [latest release](https://github.com/ezzuldinSt/LSpoof/releases/latest). |
| **2** | **Inject** | Add the dylib to your decrypted Google Maps IPA with an injection tool such as **Sideloadly** (its *Inject dylibs/frameworks* option), **Feather** or **Azule**. |
| **3** | **Install** | Sign and install the result with **Sideloadly**, **AltStore** or **SideStore**. With a free Apple ID, refresh the app every 7 days. |
| **4** | **Open** | Open Maps and tap the floating **Location** button. That's the LSpoof picker. |

**To update**, swap the new dylib in for the old copy, re-sign the IPA and reinstall it with the same tool.

<details>
<summary><b>Check the download</b></summary>

<br>

Put `LocationSpoofer.dylib` and `SHA256SUMS` in the same folder, then:

```sh
# macOS
shasum -a 256 -c SHA256SUMS

# Linux
sha256sum -c SHA256SUMS
```

On Windows, run `Get-FileHash LocationSpoofer.dylib` in PowerShell and compare the hash with the one in `SHA256SUMS`.

</details>

> [!NOTE]
> Google sign-in, notifications and other features tied to the app's entitlements can behave differently in a re-signed app. That comes from re-signing, not from LSpoof.

<br>

## 🧭 Guides

**Open the picker** by tapping the floating **Location** button, twice while a route plays. If you've hidden the button, hold **three fingers** on the screen for a moment instead.

The picker is one full map with a panel in front of it. The three tabs are at the bottom of the panel, within reach of your thumb: **Location** for one spot, **Route** for a trip, and **Saved** for the places and routes you keep.

**Drag the panel** to the height you need:

| | Low | Half | Full |
|---|---|---|---|
| **Location** | The place and **Apply location** | Search, coordinates, saving and links | The same: it all fits at half |
| **Route** | Distance and time with **Start route**, or the time left and the controls while a route plays | From, the stops and To | The whole planner |
| **Saved** | Only the tabs, for a look at the map | The first rows | The whole list, scrolling |

Tapping the handle switches heights too, and each tab keeps the height you left it at until you close the picker. A phone on its side has room for a panel beside the map instead.

The header always shows what the app sees right now: **Off**, **Holding location**, **Moving** or **Paused**, and while a route waits, what for and how much longer: **Red light 0:29**.

<details>
<summary><b>Everything the floating button can do</b></summary>

<br>

- **It shows the state at a glance:** plain glass when off, and a coloured disc with its own symbol while holding, moving or paused. While a route plays, a ring around it fills up with progress. At a red light, a stop or a gate it turns orange and counts down to when the route moves on.
- **Tap it while a route plays** and a small player grows out of it: where the route goes, the time left and your speed, with **Slower**, **Pause** and **Faster**. Tap the bar, or the button again, for all of LSpoof. A touch in the app closes the player and still reaches the app, and after 8 seconds without use it closes by itself.
- **A red dot on its edge** means your real route is being recorded.
- **Move it anywhere.** Drag it, or throw it: it lands on the side you threw it toward and remembers its spot. After a few seconds without use it fades back so it stays out of the way.
- **Tuck it away.** Push or flick it into the left or right edge and it becomes a small tab, which still shows route progress, and the red dot. Tap the tab to bring it back.
- **Touch and hold it** for quick actions without opening the picker:
  - the live status;
  - **Slower · Pause · Faster** while a route plays (the menu stays open, so you can tap several times);
  - **Stop and hold here**;
  - **Resume route** after a route stopped part-way, with where it carries on from and the time left;
  - **Apply last location** when off;
  - **Joystick**, to move the location by hand (see [Move it by hand](#move-it-by-hand));
  - **Start recording** and **Stop recording** (see [Record where you go](#record-where-you-go));
  - **Open LSpoof**, **Tuck into edge**, and **Turn off** when on.
- **VoiceOver** offers the same actions, plus moving the button, as custom actions. Activating the button always opens the picker.
- **The three-finger shortcut** needs at least three fingers held for 0.8 seconds. Lifting below three fingers cancels it, and closing the picker with fingers still down waits for you to let go before it can open again.
- The button only takes touches on itself and never takes over the app's key window. It's tracked per window, and survives the app going to the background and back. You can hide it in Settings.

</details>

### Hold a location

<p align="center"><img src="assets/readme/guide-location.svg" width="100%" alt="Guide: search for a place or tap a category, pick a result, then apply it so the app sees you there."></p>

1. **Find the spot.** Search, tap a category such as **Coffee** or **Hotels**, tap the map to drop a pin, or use **Coordinates**, **Link** or **My location**.
2. **Check it.** The panel shows the place name and its coordinates. Drag the pin to fine-tune it.
3. **Tap Apply location.** The header changes to **Holding location** and the app sees you there. The same button now reads **Back to** and the app's name: tap it and carry on.

**Turn off** at the bottom always stops spoofing, and the app gets its real location again. The message offers **Apply again**, or **Resume route** when a route was under way.

<details>
<summary><b>All the details</b></summary>

<br>

- **The map fills the picker** on every tab, with the header and the panel floating over it. The map keeps what you were looking at clear of the panel.
- **Everything stands on glass:** the header and the panel, and Search, Coordinates, Schedule and Settings over them (Liquid Glass on iOS 26, a blur before that). The higher the panel, the denser its glass, so it's easy to read.
- **The header shows what is applied now**, separately from the spot you're looking at. Touch and hold it to copy the coordinates being held. A playing route adds the time left and a thin progress bar there; on the Route tab the panel has them.
- **Search suggests places as you type**, with the matching text in bold and the distance and direction: from the applied location while the map shows it, as on the Saved tab, otherwise from the centre of the map. The list says which. Before you type, it offers categories: Coffee, Restaurants, Hotels, Parks and more.
  - **My real location** finds where the phone really is, using the access the app already has, and **Applied location** is the spot the app sees now. Both work for a location, From, To and stops, and say why when there is nothing to use.
  - Pasted coordinates or a map link turn into a **Use …** row.
  - When nothing is found, **Search a wider area** tries again over a bigger region.
- **Pins:** tap the map to drop one (double-tap still zooms), and drag a pin to move it. A dropped pin gets the name of its street, and so do From, To and stops you tap on the map and a spot where a route was stopped. Where Apple Maps knows none, the coordinates stand there.
- **Apply location** (or **Replace location** while something is applied) stops any route that is moving or paused and holds the new spot.
- **Remember last selection** in Settings keeps the last spot ready to preview and apply again. Turning that setting off forgets it.
- **Offline**, coordinates and saved places still work. Map errors offer **Retry**, and search errors explain how to try again or enter coordinates instead.
- Search and directions requests are canceled when you change what you typed, switch tabs, close the picker or leave the app, so an old answer can never replace a newer one.

</details>

### Play a route

<p align="center"><img src="assets/readme/guide-route.svg" width="100%" alt="Guide: set From and To and add stops, choose what to follow, set the speed with the slider, then start the route."></p>

1. **Set From and To.** Search, use coordinates or a saved place, or tap the map. **Map taps set** (From / Stop / To) decides what the next tap fills in. Add up to **10 stops** in between.
2. **Pick what to follow:** **Streets on foot**, **Roads** or a **Straight line**. Each leg between stops can have its own.
3. **Set the speed and motion:** drag the slider, tap Walk (5 km/h), Jog (8), Run (12), Bike (15) or Drive (50) under it, or tap the number and type. Then **Steady speed** or **Smooth**, and how much the speed varies.
4. **Tap Start route** (or **Replace with this route** when something is already applied).

While it plays, the panel goes low and shows the **time left**, your speed, the arrival time and a progress bar with the stops marked. Under them are the schedule, **Slower**, **Pause**, **Faster** and **Turn off**.

<details>
<summary><b>Planning a route</b></summary>

<br>

- **A, 1, 2, B:** From, the stops and To have the same letters and numbers in the list and on the map, and small arrows on the line show which way it goes.
- **Stops:** with From and To set, a new stop goes where it's on the way, not to the end. **Put last** in the message moves it there. Each stop's menu can change it, move it earlier or later, or remove it. Pins can be dragged, and **Reverse the route** flips From, To and the stops.
- **Undo:** the arrow in the corner of the map takes back your last change, up to 30 in a row: a moved pin, a new From or To, stops, a reversed route, paths, drawings, speeds, waits, the type of a place, and an import or a saved route that replaced your plan. The route from before comes straight back, without looking it up again.
- **Streets on foot** and **Roads** come from Apple Maps, leg by leg through every stop, and are fetched again when you change what to follow. On foot, the way goes on in a straight line to the pin itself when it's off the street, up to 150 m, such as inside a building.
- A **Straight line** follows no streets: it runs from one place to the next and needs no connection. **Draw on the map** shapes it, with the panel out of the way: tap along the way in order, with **Undo** for the last point, then **Done**. Zoom in to draw through a building. The points you draw belong to the line and don't count as stops.
- **Speeds:** Walk 5 km/h, Jog 8 km/h, Run 12 km/h, Bike 15 km/h and Drive 50 km/h are notches on the slider: you feel a tick at each, and it holds on to them a little. In between you get round values, and the number takes anything from 1 to 500 km/h (1 to 310 mph). The trip time follows while you drag. The speed is separate from what you follow, so Bike is a speed, not cycling directions. Imported tracks with times also offer **Recorded**, which replays the trip at its own pace.
- **A different way for each leg.** With stops, each leg (From to the first stop, stop to stop, the last stop to To) can go its own way, for example drive to a car park, walk to a stop, then drive on.
  - The row under From and under each stop shows how the next leg goes, with a walking, car or arrow marker on the line.
  - Tap that row, or open **Next leg** in the stop's menu, to choose what the leg follows (**Streets on foot**, **Roads** or a **Straight line**), to draw it, and to set its speed: **Route speed** (the one for the whole route), Walk, Jog, Run, Bike, Drive or a custom value.
  - Getting into or out of the car also sets the matching speed (Walk 5 km/h, Drive 50 km/h), which you can change.
  - Changing what one leg follows looks up only that leg. A speed change needs no lookup and applies right away, even while the route plays.
  - Legs without a setting of their own go along when the route's changes.
  - A stop added in the middle of a leg passes the leg's settings on to both halves, and a drawn line is shared between them.
- **Motion:** **Steady speed**, or **Smooth** (Gentle, Normal or Sporty), which speeds up from a stop, slows for corners and brakes before stops and the destination. Where walking and driving legs meet, smooth motion comes to a stop and sets off again at the new leg's pace, and each leg speeds up and brakes like its own mode.
- **Speed variation**, in the motion menu, lets the speed drift around the one you set, from **1** (up to 3 % either way) to **5** (up to 22 %), or **Off**. It changes gradually along the way, and differently each time you start a route. The first time you pick Jog or Run it turns on at **2**. A recorded pace is never varied.
- **Wait at each stop:** pause at every stop for 15 seconds to 5 minutes, or a custom time.
- **Wait here**, in a stop's menu, gives that stop a wait of its own, longer, shorter or none. **1 min** is meant for a gate or barrier: add a stop where it stands. You can change it while the route plays, even while it's waiting there.
- **Type of place**, in a stop's menu and behind the building button next to To, says what is there:
  - **Parking garage:** pick a floor from 1 to 10. The location drives into the garage, goes once around for each floor at no more than 12 km/h (7 mph), and parks. The altitude rises 3 m per floor and the position gets less exact, as between concrete walls. When the next leg uses the same path, it drives down again first; on foot it leaves by the stairs.
  - **Drive-thru:** goes around the building at no more than 8 km/h (5 mph), stops for 1 to 2 minutes at the speaker and again at the window, then drives on. **Wait here** sets another time for both stops.
  - **Gate** (stops only): waits a minute, or as long as **Wait here** says.
  - **Goes around** picks counterclockwise or clockwise.
  - The path around it has a usual size. **Use the real building** asks OpenStreetMap for the building's outline and, where it's mapped, the drive-thru's lane. It sends the coordinates of that place, and asks you before the first time. **Stop asking OpenStreetMap**, in the same menu, takes that back, and **Report a map error** opens OpenStreetMap's page for wrong or missing buildings.
- **Finish in** works out the speed for you:
  - **Match Apple Maps** uses Apple's arrival estimate (not with straight or drawn lines, which Apple Maps knows no time for);
  - **As recorded** keeps a track's own timing;
  - **Finish in…** takes a trip time in minutes, waits included.

  It changes the route speed. Legs with their own speed keep it, so when every leg has its own speed there is nothing for it to change.
- **Starting:** a new route draft leaves whatever is applied running until you start it. **Replace with this route** asks first, then starts at From.
- **Saving:** the bookmark button next to **Share** saves the route under a name (see [Save places and routes](#save-places-and-routes)).

</details>

<details>
<summary><b>Real roads: limits, lights, tunnels and traffic</b></summary>

<br>

**Real roads**, under the motion menu, shows up when a part of the route follows roads. Each part of it can be on or off:

- **Speed limits:** **Drive** goes as fast as each street allows instead of 50 km/h. Where no limit is known, it goes at the street's usual speed. **Over or under the limit** sets how far to stray from it, and **Slower** and **Faster** do the same in steps of 10 % while the route plays, for that route only. Tap **Drive** to go back to the limit itself. Any other speed, for the route or for one leg, stays as you set it.
- **Lights and stop signs:** nearly half of the lights are red, for 4 to 45 seconds. Which ones changes each time you start the route. Stop signs take a moment, and gates and barriers 30 to 75 seconds.
- **No signal in tunnels:** the app gets no new position from the entrance to the exit, then catches up at once. If it asks for its location inside, it gets the last one from before the tunnel, with the time that one had. Some apps then estimate the way by themselves, as on a real drive: in Google Maps the dot goes on through the tunnel. Exported files have the same gap.
- **Current traffic:** each driving leg at the Drive speed takes as long as Apple Maps says it takes right now. A long drive asks again every 15 minutes.

Turning on the limits or the lights also turns on **Smooth** motion, so the location brakes and speeds up like a car, and the first time the limits come on, the speed varies a little (**2**).

**Where it comes from.** Limits, lights, signs, gates and tunnels are OpenStreetMap's, so they are as complete as its map of the area: the line under the menu says how much is known for your route. LSpoof asks before it uses them for the first time, because the line of your driving route, with its start and end, goes to two public servers, `valhalla1.openstreetmap.de` and `overpass-api.de`. They're only asked while one of the first three is on, or for the building at a stop marked as a garage or drive-thru. What was found is saved with the route, so a saved route plays the same offline. If something is wrong or missing on the map, **Report a map error**, in the same menu, opens OpenStreetMap's [page for reporting it](https://www.openstreetmap.org/fixthemap). Map data © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright).

</details>

<details>
<summary><b>While a route plays</b></summary>

<br>

- **The planner folds into one line.** **Edit route** opens it again at full height and **Done** folds it. Until then, taps on the map and its pins change nothing, so a stray tap can't replace the route.
- **On the map,** a new route draws itself in, the part already travelled turns grey, and passed stops become checkmarks. The applied position has its own marker.
- **Live changes:** **Slower** and **Faster** change the speed without restarting. On a leg with its own speed they step that leg's speed, and the card says **on this leg**. Changes to motion, waits or speed apply to the route that is playing.
- **The map follows the route.** Move it yourself, and it stays where you put it for ten seconds before it follows again.
- **The numbers agree:** the time left, **Finish in** and exported files all time each leg at its own speed, the same way playback does. The countdown keeps going while the route waits at a stop.
- **Pause / Resume**, **Hold here** (further up in the panel) and **Turn off** each do something different, and route controls stay available from the Location and Saved tabs through a labelled menu.
- **Arriving** holds the destination and keeps it, even with the picker closed. **Replay route** starts the same path again from From.
- **Paused** locations report a speed of zero.
- **Leaving the app** pauses playback, and it resumes when you come back. A route you paused yourself stays paused.
- **Keep routes moving in the background** (in Settings) keeps playback going for as long as iOS keeps the app running in the background, for example in an app with background location. iOS still suspends most apps, and a suspended route carries on from where it was when the app wakes up.
- How often the app hears about the new position still depends on how the app itself uses Core Location.

</details>

<details>
<summary><b>Resume after a relaunch</b></summary>

<br>

When a route starts, LSpoof writes it to a file in the app's Application Support folder: its places, path, stops and name, in the versioned format described in [`Source/LSRouteArchive.h`](Source/LSRouteArchive.h). Every five seconds, and when you pause, it also saves a checkpoint with the distance covered, the next stop, any wait left at a stop, and the speed, motion and waits.

If the app quits or is closed part-way through a route:

- The next launch holds the last checkpoint, as before.
- It also offers **Resume route**, with where it carries on from and what's left ("From about 3.2 km · 12 min left"). You'll find it on the Route tab (the picker opens on it) and in the floating button's touch-and-hold menu.
- **Resume route** continues from that point with the same speed, motion and waits, each leg's own path and speed, each stop's own wait, and the rest of any wait at a stop. **Replay route** starts over from From.

**Stop and hold here** leaves the same offer. A route that has arrived offers nothing to resume, and applying another location or **Turn off** clears the saved route. The message after **Turn off** still offers **Resume route** for a few seconds, also in the middle of a route. If the saved route can't be read, LSpoof keeps the held location and quietly drops the route.

</details>

### Move it by hand

The **joystick** moves the applied location wherever you push it. Up is north, and the further you push, the faster it goes. The side you push to lights up, and a tap under your thumb tells you when you're at full speed.

1. **Touch and hold the floating button and choose Joystick**, or tap **Joystick** at the bottom of the picker while a spot is held.
2. **Push the stick.** Let go and the location stops and stays there. The lock keeps it going without your finger.
3. **Tap the speed** for Walk, Jog, Run, Bike or Drive, or go **Slower** or **Faster** step by step. **✕** closes the joystick, and the location stays where it is.

<details>
<summary><b>All the details</b></summary>

<br>

- It starts where the location is held. With nothing applied it starts at your real location. A playing route stops where it is, and **Resume route** can carry on with it later.
- Drag the joystick by its edges to move it. It comes back where you left it.
- **Speed variation**, in the motion menu of the Route tab, applies here too.
- **A game controller** connected to the phone works while the joystick is open: the left stick or the D-pad moves, **L1** and **R1** change the speed, and **A** keeps going in the direction you hold, or stops. After 3 seconds without a touch, the joystick shrinks to a small label with the speed, so it doesn't cover the app; tap it to bring the joystick back. In a game that uses the controller itself, both react to it.
- With VoiceOver, the joystick's actions go in each of the eight directions, and stop.
- It stops while the picker is open, and when you leave the app. With the lock and **Keep routes moving in the background** on, it keeps going for as long as iOS keeps the app running.
- Starting a route or turning LSpoof off closes it.

</details>

### Record where you go

**Record**, next to **Import** on the Route tab, keeps the route the phone really takes: position, speed, altitude and time. It never changes what the app sees, and it always records your real location, also while LSpoof is holding a spot or playing a route.

1. **Tap Record**, or touch and hold the floating button and choose **Start recording**.
2. **Go.** The card on the Route tab shows the time, the distance and your speed.
3. **Tap Stop**, name the route, and choose **Save**, or **Save and export** as GPX, TCX or FIT. It goes to your saved routes and replays at its own pace.

<details>
<summary><b>All the details</b></summary>

<br>

- LSpoof uses the location access the app already has. It needs **Precise Location**, and says so when that's off.
- In the background, recording goes on only in apps that may use location there. In other apps it lasts while the app is open, and the card tells you which it is.
- Every point is written to a file as it comes. If the app closes during a recording, the next launch offers to continue or save it.
- Standing still becomes a pause, not a cloud of points, and very rough positions are left out.
- Exports keep the altitude and speed the phone measured. A replay uses the altitude from Settings, like every route.
- One recording is kept at a time, until you save or discard it.

</details>

### Go to exact coordinates

<p align="center"><img src="assets/readme/guide-coordinates.svg" width="100%" alt="Guide: tap Coordinates, paste coordinates or a map link or type them, drag the map to fine-tune, then use the spot."></p>

1. **Tap Coordinates** on the Location tab, or in any place search.
2. **Paste or type.** One field reads decimal pairs (`48.8584, 2.2945`), degrees, minutes and seconds (`48°51'29.6"N 2°17'40.2"E`) and Apple Maps, Google Maps or Waze links. There are also separate latitude and longitude fields with N/S and E/W switches.
3. **Fine-tune and use it.** Drag the small map to adjust the spot, with **Undo**, then tap **Use this spot**.

<details>
<summary><b>All the details</b></summary>

<br>

- Input accepts negative values, your language's digits, and a decimal point or comma.
- Errors appear beside the field, with a symbol. Typing never rewrites what you're entering.
- With a keyboard, Option-arrow keys nudge the spot.

</details>

<details>
<summary><b>Map links</b></summary>

<br>

**Bring a place or directions in.** Share it from Apple Maps, Google Maps or Waze, then use **Link** on the Location tab or **Import → Paste map link** on the Route tab.

- Short links such as `maps.app.goo.gl` are opened first to see where they point.
- A link to one place becomes a location, or the selected endpoint on the Route tab.
- A directions link fills From, the stops and To, and picks streets on foot or roads, and the speed, from the link. Only the first 10 stops are kept.
- A link that starts at "My location" uses the applied location, or your real location, or asks you for From.

**Send a route out.** **Share route** creates an Apple Maps, Google Maps or Waze link.

| App | What the link keeps |
|---|---|
| Apple Maps | Every stop. The device that opens it needs iOS 18.4 or later to show them. |
| Google Maps | From, To and up to 9 stops. |
| Waze | Only the destination, and it always drives. |

A link has one travel mode for the whole trip, so it uses the first leg's. When the legs differ, the share menu says so under the Apple Maps and Google Maps links. Map apps can't show a straight or drawn line, so those legs are shared as walking, or as driving at car speeds.

</details>

<details>
<summary><b>GPX, TCX and FIT files</b></summary>

<br>

- **Import → Open GPX, TCX or FIT file…** plays back a recorded trip. LSpoof uses the track points first, then route points, then waypoints. A track with times can play at its recorded pace, sped up or slowed down with **Finish in**.
- **Share route → Export** writes the route as GPX, TCX (for Garmin and Strava) or a FIT activity. It's timed at the speed, motion and waits you chose, with each leg at its own speed. A file names one activity type: with mixed legs, it's the longest leg's.
- The exports were checked with Garmin's FIT SDK and common GPX and TCX readers.

</details>

### Save places and routes

<p align="center"><img src="assets/readme/guide-saved.svg" width="100%" alt="Guide: open Saved, tap the more button or touch and hold a row, then apply, rename, copy or share it."></p>

- **Tap** a saved or recent place to preview it on the Location tab, then **Apply** it.
- **Swipe right** to apply it straight away, **swipe left** to rename or delete it.
- **Touch and hold** (or tap **···**) for a map preview and a menu: Apply now, Show on map, Rename, Copy, Share, Wander radius, Move and Delete.
- **Recently applied** keeps your last five spots, so a place you used is never lost.

<details>
<summary><b>Saved places</b></summary>

<br>

- **Save place** asks for a name. You can keep up to 50 places. At the limit, new saves are refused with a message, and existing places are never pushed out. Older lists with more than 50 entries stay as they are, and new saves wait until you're below the limit.
- Each row shows the distance, when it was saved or used, and its wander radius.
- **Reorder** mode adds drag handles and only moves saved places.
- Deleting a place, removing a recent and **Clear** happen at once and offer **Undo**.
- With six or more saved places, a filter field appears. If nothing matches, you can search for places with the same text.
- **Recently applied** keeps up to five different spots and uses the searched or saved name when there is one.
- **Wander radius** in a place's menu sets how far that place may drift while held: the Settings radius, no drift, 10 to 250 m, or a custom value up to 1,000 m. Applying the place uses its radius.

</details>

<details>
<summary><b>Saved routes</b></summary>

<br>

- **Saving:** once a route is built or imported, the bookmark button next to **Share** on the Route tab asks for a name and saves the whole route:
  - From, the stops and To;
  - the path with its streets, or as you drew it, so it opens again without new directions, even offline;
  - each leg's own path and speed, and each stop's own wait;
  - a recorded track and its timing;
  - the speed, motion and waits.

  The button fills in once the route is saved. Tapping it again offers to save another copy. You can keep up to 50 routes, and existing routes are never pushed out.
- **On the Saved tab,** saved routes have their own section between saved places and recents, newest first. Each row shows the distance, the number of stops, what it follows, when it was saved, and From → To unless its name says that already.
- **Tap a route** to open it in the Route planner as a draft. It doesn't start until you tap **Start route**. Opening it also sets the planner's speed, motion and waits to the saved ones.
- **Swipe right** to **Start** it (it asks first if it would replace what's applied). **Swipe left** to rename or delete it.
- **Touch and hold** for a map preview of the whole route and a menu: Start route, Open in Route planner (Preview), Rename, Share and Delete. Deleting offers **Undo**.
- **Share** sends a planned route as an Apple Maps link through its places, and a recorded track as a GPX file.
- **The filter field** matches route names and the names of the places they pass through. It appears once saved places and routes add up to six.
- Saved routes are kept in a JSON file in the app's Application Support folder rather than in its preferences, because a recorded track can be large.

</details>

### Schedule it

<p align="center"><img src="assets/readme/guide-schedule.svg" width="100%" alt="Guide: tap the clock next to Apply, pick a start time or a quick choice, optionally turn off later or repeat daily, then Schedule."></p>

1. **Tap the clock** next to **Apply location** or **Start route**.
2. **Pick when it starts:** a date and time, or a quick choice such as **In 15 min** or **In 1 hour**.
3. **Optionally** turn it off at a set time, or repeat it every day, then tap **Schedule**.

The summary at the top says when it starts and ends. While something is scheduled, the clock shows a dot: tap it to see the summary, **Change** the schedule, or **Cancel schedule** (with **Undo**, unless a scheduled route has already started).

A schedule that repeats keeps its time of day when you travel or the clocks change. To repeat, it has to turn off within 24 hours of its start.

> [!NOTE]
> iOS only lets LSpoof act on time while the app is open or running in the background. If the app is closed at the start time, a scheduled location is applied the next time you open it, and a scheduled route is skipped if it's more than 15 minutes late. The picker tells you when a start was late or missed.

### Make it yours

<p align="center"><img src="assets/readme/guide-settings.svg" width="100%" alt="Guide: tap the gear, set altitude, course and natural wander, then back up to a file or the clipboard."></p>

Tap the **gear** in the picker's header. Every change applies right away, in the app too. A number you type applies when you tap **Done**. **Undo** in the corner takes back what you changed, step by step, for as long as Settings is open.

| Setting | What it does |
|---|---|
| **Altitude** | The altitude sent with held spots and routes. |
| **Course** | The direction a held spot faces. A route always faces the way it travels. |
| **Wander while holding** | A held spot drifts slowly toward new points inside a radius you choose, at a varying pace, with a little small-scale movement on top. A small street map shows the circle to scale: drag it to resize, or use the slider or an exact value. |
| **Real location on map** | Shows your real position as a separate gray dot on the picker map. The app itself still sees the spoofed spot. |
| **Floating button** | Shows or hides the button. Without it, hold three fingers on the screen to open the picker. |
| **Speed and distance** | Kilometers and km/h, or miles and mph. **Automatic** follows your region. Files and backups are the same either way. |
| **Keep routes moving in the background** | Keeps a route playing after you leave the app, for as long as iOS keeps the app running. |
| **Remember last selection** | Keeps your last spot ready to apply again. |

<details>
<summary><b>Backup and restore</b></summary>

<br>

- **Export backup file** or **Copy backup** saves your saved places, saved routes, recent locations and settings as JSON. **Restore from file** and **Restore from clipboard** bring them back.
- Before restoring, LSpoof shows what the backup contains and asks whether to **merge** it with what you have or **replace** it. Merging keeps the newest recent locations of both.
- Saved routes are an extra `routes` list in the same version 1 backup format. Older LSpoof versions ignore them and still restore everything else, and a backup made before saved routes leaves your saved routes alone, even with Replace.
- Routes with recorded tracks make backups larger, up to about 1.6 MB for a 50,000-point track. Files up to 128 MB are accepted, which covers 50 of the largest.

</details>

<details>
<summary><b>Your real location</b></summary>

<br>

- The gray dot uses the permission the app already has. LSpoof never asks for location permission itself.
- It has its own button to centre the map on it, and a message when it isn't available.
- Updates stop when the picker closes or the app goes to the background.

</details>

<details>
<summary><b>Accessibility</b></summary>

<br>

- **Text:** Dynamic Type (layouts restack at accessibility sizes), wrapping labels and Bold Text. Button and navigation text scales within limits so actions stay reachable on small screens.
- **Colour:** semantic light and dark colours with Increase Contrast variants. State is never shown by colour alone, and Differentiate Without Color adds symbols and outlines.
- **Motion and transparency:** Reduce Motion swaps springs and moving effects for fades, and Reduce Transparency makes glass surfaces solid.
- **VoiceOver and Voice Control:** names, values and custom actions throughout, such as swiping up or down on the panel's handle to change its height, with at least 44-point touch targets.
- **Keyboard:** keyboard-aware scrolling, Escape and back to dismiss, **⌘1/⌘2/⌘3** for the tabs, **⌘F** to search, **⌘Z** to undo in the planner and in Settings, and **⌘S** to save a schedule.
- **No gestures required:** coordinate entry and row menus offer alternatives to map gestures and drag-to-reorder.

</details>

<br>

## 🔧 How it works

<p align="center"><img src="assets/readme/how-it-works.svg" width="100%" alt="Diagram: your app asks Core Location or MapKit where you are, LSpoof's hooks inside the app answer with the spot you chose, and when LSpoof is off iOS answers with your real location."></p>

LSpoof loads into the app when it starts (it's added as an `LC_LOAD_DYLIB` load command). From inside the app, it answers the app's location requests with the spot or route you chose. Nothing outside that app changes: it isn't a device-wide GPS override.

LSpoof is always in one of four states:

<p align="center"><img src="assets/readme/states.svg" width="100%" alt="Diagram of the four states. Off goes to Holding with Apply location, or to Moving with Start route. Holding goes to Moving with Start route. Moving goes to Paused when you pause or leave the app, and back with Resume. Moving goes to Holding when the route arrives or you tap Hold here."></p>

**Turn off** goes back to Off from any of them. One session controller owns the state for as long as the app runs, and every location the app receives comes from a consistent snapshot of it. Opening or closing the picker never interrupts it.

<details>
<summary><b>What LSpoof hooks</b></summary>

<br>

| Hook | What happens while LSpoof is on |
|---|---|
| `CLLocationManager.setDelegate:` | Delegates from the app (not from system frameworks) that implement `locationManager:didUpdateLocations:` or the legacy `locationManager:didUpdateToLocation:fromLocation:` receive simulated locations. Both legacy arguments use simulated history. |
| `locationManager:didFailWithError:` | On the same delegates, only `kCLErrorLocationUnknown` (no real fix yet, for example indoors) is held back. A simulated location is delivered instead if none arrived in the last 10 seconds or since the last `requestLocation`. `kCLErrorDenied` and every other error always reach the app. |
| `startUpdatingLocation` / `stopUpdatingLocation`<br>`startMonitoringSignificantLocationChanges` / `stopMonitoringSignificantLocationChanges` | Register the managers the app is running, so they get simulated locations even while the phone lies still: every second while moving, and whenever a new spot is applied. Standard updates honour the app's `distanceFilter`, and significant-change monitoring delivers only after about 500 m, as iOS does. Only managers created on the main thread are covered. In the background, only standard updates the app allowed there, and significant changes with Always access. |
| `CLLocationManager.requestLocation` | A one-shot request on a main-thread manager gets one simulated location right away instead of waiting for a real fix, and no real fix or failure follows it. An app that keeps asking is answered once a second. Requests from other threads go to iOS, and their result is replaced as above. `stopUpdatingLocation` cancels a pending answer. |
| `CLLocationManager.location` | The synchronous getter returns the simulated location, for an app that has location access. |
| `MKUserLocation.location` | MapKit's user location returns the simulated location. |

- **Speed and course:** simulated locations carry valid speed and course accuracies. While moving, along a route or by hand, they report the speed and direction of travel. While holding, the speed is 0 and the course is the one set in Settings. While paused, the speed is 0 and the course is marked invalid, as on a phone standing still.
- **When LSpoof is off,** every hook passes the original values and calls straight through. Turning it off starts the app's location updates again, so the real location arrives at once and not only when the phone moves.
- **In a tunnel** (with **No signal in tunnels** on), updates are held back until the exit. The getters return the last location from before it, with its original time, and a new `requestLocation` or `startUpdatingLocation` is answered with it once.
- **Permissions stay real.** Authorization status and Location Services availability always come from iOS: an app without location access gets iOS's own answer to every request.
- **Touches:** the floating button works by wrapping `UIApplication.sendEvent:`, keeping the original implementation. It handles custom `UIApplication` subclasses, and the picker opens in the window you were using.

</details>

<details>
<summary><b>What LSpoof doesn't cover</b></summary>

<br>

- Swift's `CLLocationUpdate.liveUpdates()` and `CLBackgroundActivitySession`
- Heading (compass) callbacks
- Visits and geofences
- Delegates that belong to system frameworks
- Location from the cell network, Wi-Fi or IP address, and server-side IP checks

Whether a particular app works depends on how it reads your location, so test with the app you use.

</details>

<br>

## ❓ FAQ

<details>
<summary><b>The app installs but crashes or won't open.</b></summary>

<br>

The IPA is almost certainly still encrypted. Decrypt it first (see [Get started](#-get-started)), then inject and sign it again.

</details>

<details>
<summary><b>Does it change my location in other apps?</b></summary>

<br>

No. LSpoof only lives inside the app you injected it into. Every other app, and the system, still sees your real location.

</details>

<details>
<summary><b>The app still knows roughly where I really am.</b></summary>

<br>

Some apps also estimate your location on their servers from your IP address or network. That happens outside the app's location requests, so LSpoof can't change it.

</details>

<details>
<summary><b>Does LSpoof send my data anywhere?</b></summary>

<br>

It has no server of its own and no analytics. Search, street names, directions and traffic come from Apple Maps, and a shortened map link is opened to see where it points. With **Real roads** on, the line of a driving route goes to two OpenStreetMap servers, and the coordinates of a garage or drive-thru to one of them for the outline of its building. LSpoof asks you before the first time, for each of the two, and those requests carry its name, so the servers' operators know what they come from. Saved places, routes and recordings stay on your device unless you share them.

</details>

<details>
<summary><b>My route stops when I leave the app.</b></summary>

<br>

That's the default: leaving the app pauses the route, and it resumes when you come back. Turn on **Keep routes moving in the background** in Settings to keep it going. iOS still suspends most apps after a while, and the route carries on from where it was when the app wakes up.

</details>

<details>
<summary><b>The app was closed in the middle of a route.</b></summary>

<br>

Open it again and tap **Resume route** on the Route tab, or in the floating button's touch-and-hold menu. It carries on from the last checkpoint with the same speed and settings.

</details>

<details>
<summary><b>A scheduled route didn't start.</b></summary>

<br>

iOS only lets LSpoof act while the app is open or running in the background. A scheduled route that would start more than 15 minutes late is skipped, and the picker tells you. A scheduled location is applied the next time you open the app.

</details>

<details>
<summary><b>Sign-in or notifications don't work.</b></summary>

<br>

Those features depend on the app's original entitlements, which re-signing can change. It happens with or without LSpoof.

</details>

<br>

## 🧰 Build from source

Install [Theos](https://theos.dev/docs/Installation-Linux.html) and set `THEOS` to its folder, then run:

```sh
make clean
make FINALPACKAGE=1 DEBUG=0
```

The release build is `.theos/obj/LocationSpoofer.dylib` (optimized, stripped and ad hoc signed). For a debug build, run `make DEBUG=1`. It goes to `.theos/obj/debug/LocationSpoofer.dylib`.

<details>
<summary><b>Tests, CI and toolchain</b></summary>

<br>

- **Tests:** `Tests/run.sh` runs the host tests for the motion model, speed units, the track codecs, the recorder, GPX/TCX/FIT reading and writing, map links, matching roads to a route, and the saved route format and store. The C tests need only a C compiler (`Tests/run.sh c`). The Objective-C tests use Foundation on macOS, or GNUstep on Linux:

  ```sh
  apt install clang gnustep-make libgnustep-base-dev libblocksruntime-dev
  ```
- **CI:** the GitHub Actions workflow in [`.github/workflows/build.yml`](.github/workflows/build.yml) is set up to run the tests and the same release build on pushes to `main`, pull requests and `v*` tags, and to attach **LocationSpoofer.dylib** and **SHA256SUMS** to each run.
- **Toolchain:** the SDK is pinned to iPhoneOS **16.5**, with an iOS **16.0** deployment target, `arm64` and ARC. The Linux build is verified with Theos revision `dd5c14bb9d91311e221d51b5bfb8c9e5948156db` and the official Linux Clang 11.1.0 toolchain.

</details>

## 📮 Contact

For bugs and ideas, open an [issue](https://github.com/ezzuldinSt/LSpoof/issues). For anything else, also if you run one of the map servers LSpoof asks, write to [lspoof@tingmail.xyz](mailto:lspoof@tingmail.xyz).

<br>

<div align="center">

<sub>LSpoof only changes what one app on your own device sees. Use it with apps you have the right to modify, and respect their terms.</sub>

<br><br>

<a href="#top"><img alt="Back to top" src="assets/readme/badges/top.svg"></a>

</div>
