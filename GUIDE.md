# Your Neon atom: a short guide

Thank you for testing the Neon Network. Your **atom** is a converted Helium hotspot: it listens to
Meshtastic radios around it, passes their messages on, and earns **photons** for the coverage it gives.
Atoms talk to each other over the internet through the **Plasma**, and to the network's **electrodes**
(the servers that count photons). This is a test network: things may change, and the NEON token is not
on the main Solana network yet.

## 1. Plug it in

Starting from an old hotspot? How to write the card for a RAK Hotspot or a Nebra, step by step:
**[element10.network/install.html](https://element10.network/install.html)**.

1. Connect the antenna before the power (a radio without its antenna can be damaged).
2. Connect a network cable to your router, then the power.
3. Wait up to 30 minutes the first time.

No cable? (A RAK Hotspot only: a Nebra always needs the cable.) A few minutes after you switch it on (up
to about 5 the first time **(verify)**), the atom opens its own Wi-Fi called **Neon Setup …**. Join it with your phone: a page opens by itself (if not, open
**http://10.42.0.1** in the browser; if the phone says the network has no internet, choose to stay connected).
Choose your home Wi-Fi, type its password and press **Join**. The Neon Setup network goes away: put your phone
back on your home Wi-Fi, wait up to 30 minutes while the atom installs, then go on with step 2. If it cannot
join, Neon Setup comes back after a few minutes: join it again, the page says what went wrong.

Later, with no network (moved, a new router), a RAK Hotspot opens its own Wi-Fi again after 2 minutes, now called
**Neon …**. Join it, log in with the panel password, and under **Settings → Network** choose **Wi-Fi**, then
your network, **Connect**.

## 2. Set it up

**Do it straight away.** Once the install is done, the atom waits in setup mode, open to anyone on your
network (or on its open setup Wi-Fi) until its setup page is saved. Whoever saves it first sets the atom up as
theirs. If the page does not let you set it up (it asks to log in, or says it is already set up, and you did
not do it), someone else got there first: write the SD card again and start over
(a Nebra: put its flasher card in a computer, delete `neon-flash-done.txt` on **FLASH-BOOT** and run the card
again; do not write that card anew: the copy of your old system is on it).

1. On a computer or phone on the same network, open **neon.directory**: it lists the atoms on your
   network. For a new atom it asks for your **invite code** (XXXX-XXXX, from your sign-up at element10.network):
   type it there and press **Use the code**. The page checks the
   hotspot's security chip by itself and, a minute or two later, opens the atom at its secure address. In a busy week
   (50 new atoms) it shows the day the atom's certificate comes; the atom works meanwhile.
   No code at hand? The atom still opens at **http://*atom name*.local** on your own network, and its setup page
   has a field for the code too.
2. Only if you wrote a setup password in `neon.txt` on the SD card (`NEON_SETUP_PASSWORD`; there is none by
   default) the page first asks for it, as a **setup code**; it also opens the **Neon Setup** Wi-Fi then.
   An atom reset by its owner asks for the code the reset showed them: ask whoever gave you the atom.
3. The setup page is one page: **Network connection** (Cable, or, on a RAK Hotspot, Wi-Fi), **your name** (the atom names
   itself), the **Invite code** (only if you have not typed it at neon.directory), the **Meshtastic preset**, a
   **panel password**, then **Payout wallet** and **Position**. The preset must be the one the
   Meshtastic users near you use: it often differs from region to region (in Poland from one area to the
   next), so ask your local Meshtastic group. With the wrong one the atom hears nothing. You can change it
   later under **Settings → Meshtastic → Radio**.
4. **Payout wallet:** **Connect wallet** (a Solana wallet such as Solflare or Phantom in your browser) and
   sign the message it shows (free: nothing is sent to the blockchain). The photons your atom earns go to
   that wallet. Later: **Settings → Plasma → Payout**.
5. **Position:** drop the pin where the atom stands. The network map shows it rounded to about 1 km unless
   you choose otherwise. Later: **Settings → Plasma → Position** or **Reach → Coverage map**.
6. **Save and start.** The atom restarts and asks for the password.

A printable sheet to keep with the atom (setup in short and a test checklist): [SHEET.html](SHEET.html)
(open it in a browser and print it on both sides of one A4 sheet).

## 3. Day to day

- **Atom** page: photons today and this week, and **Claim NEON** once an epoch is out (weekly).
- **Plasma** page: messages with other operators, the # Earth channel, photos, voice notes and GIFs.
- **Meshtastic** page: what your atom hears on the radio.
- **Updates install by themselves** at night (03:00 to 05:00 UTC). You can turn that off under
  **Settings → Updates**, and install by hand there.
- Leave it on and online: when an atom goes silent for 30 minutes, the electrode sends its operator a
  message on the Plasma.

## 4. What your atom shares

- **With the electrodes:** reports of the radio packets it hears (a fingerprint and the signal, not the
  messages' contents), its position as you chose to share it, and its wallet. Unless you chose to share no
  position, they also get it to about 100 m, sealed so that only they can read it (it checks who hears whom).
- **With every atom:** its name, software version, the position as shared, its wallet, the internet addresses it
  can be reached at, your profile picture and words if you set them, and the address of the Helium hotspot it was.
  Helium shows where that hotspot was registered, also if you share no position here.
- **On the electrodes' public explorer page:** its name, version, shared position and
  photons, and the wallets paid each week.
- **Public Meshtastic channels:** texts and positions whose sender allowed it ("OK to MQTT") go on to the
  electrodes and the other atoms. With a MeshCore radio, so do the nodes' announcements it hears and the texts of
  the Public channel.
- **Internet address:** the servers it talks to see it, as with any connection; the electrodes note it in their logs.
- **Maps and GIFs:** maps load their pictures from OpenStreetMap, GIFs from GIPHY: they see your internet address
  and which area or GIF you look at. That goes for the small map of a tracker of yours too; its readings stay on your atom.
- **Weather by radio:** when a phone nearby asks the atom for the weather, it asks Open-Meteo for its area (its
  position to about 1 km). Off with **Settings → Meshtastic → Node → Services on air**.
- **Messages:** direct messages between operators are end-to-end encrypted; channels are encrypted with
  their key, and # Earth can be read by every atom. Meshtastic direct messages pass through unread.
- **Help neighbours** (on by default, **Settings → Meshtastic → Node**): tells other operators how well your atom hears
  theirs. Turn it off to keep that to yourself.

Your panel password and wallet keys never leave your devices. Questions or a request to delete what the
network holds about you: write to **neon-testers@enzyme42.com**.

## 5. Giving it back or passing it on

With the atom online: **Settings → Show advanced settings** (at the bottom) **→ Reset atom**, type RESET and
confirm. It retires its key on the
network, wipes your settings, messages, wallet and Wi-Fi, and starts as new. It shows a new **setup code**: write it down
and pass it on with the atom, the setup page asks for it. At neon.directory the next owner needs an **invite code** of
their own: they sign up for one at element10.network.

## If something is wrong

- The atom is not listed at neon.directory: wait 30 minutes after the first power-up (the first start installs
  it), check that the phone or computer is on the same network, then look again. A VPN or iCloud Private Relay on it hides
  which network it is on: turn it off for that page (iPhone: Settings, Wi-Fi, the **i** of your network, Limit IP Address Tracking).
- The browser says there is no such site after **Open**: your router hides addresses that lead into your home (DNS rebind
  protection). Allow `neon.directory` in the router, or open **http://*atom name*.local** instead (it stands under **Open**). The
  browser warns there that the connection is not private, as the atom made that certificate itself: choose **Advanced**, then
  continue (Safari: **Show Details**, then visit this website).
- No internet (neon.directory does not open): the atom still works on your own network. On a phone or
  computer on that network open **http://*atom name*.local** (e.g. `http://sunny-curly-cougar.local`;
  if that does not open either, the atom's address from your router with `:8080`), with the same warning.
- The **Meshtastic** page stays empty for an hour although there are Meshtastic users nearby: check the
  Meshtastic preset (**Settings → Meshtastic → Radio**) with your local group.
- The **MeshCore** page (a MeshCore radio on USB, optional) stays almost empty: from inside a room it hears only nodes nearby. Put
  its antenna by a window or outside, 1 to 2 metres from the hotspot and its power supply. Never run it without its antenna.
- **Meshtastic** stays yellow or red in the bottom bar (the hotspot's radio does not answer): unplug the power for
  10 seconds.
- Anything else: send a screenshot of the page to **neon-testers@enzyme42.com**.
