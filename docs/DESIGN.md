# Design

The rules the interface follows now. Exact values live in `Sources/FeatherTube/App/TubeStyle.swift`; when a number here and there disagree, one of them is a bug.

## 1. Principles

1. **The pictures are the colour.** Everything else is quiet. There is one red, the icon's: what you can act on, how far you got, and LIVE. It never means that something went wrong.
2. **The system does what the system does well.** Buttons, tabs, menus, sidebar, toolbar, popovers and Settings are Apple's, in the app's accent or the one the person chose in System Settings. The app draws its own only for cards, the player's controls and ⌘K.
3. **Nothing asks to be cleared.** No unread counts, badges or dots.
4. **Nothing comes and goes beside the content.** There is no side panel. Up Next is a popover.
5. **The keyboard comes first, and the pointer can do everything too.** What only shows on hover is also in the right-click menu.
6. **Say a failure once**, in plain words, with only the actions that help.
7. **Shorts are never shown.**

The app has the features it needs. A change makes one of them faster, clearer or more dependable; it doesn't add another.

## 2. Tokens

### Colour

| Token | Dark | Light | Used for |
|---|---|---|---|
| `canvas` | #1B1B1B | white | The page |
| `surface` | #262626 | #F5F5F5 | The one raised card (Up next) and panels |
| `placeholder` | #262626 | #EBEBEB | A picture that hasn't arrived |
| `AccentColor` | #FF3338 | #E3202B | Buttons, switches, the ring, the sidebar's symbols |
| `progress` | #F5222D | #F5222D | Progress, the playhead |
| `live` | #E3202B | #E3202B | LIVE on a picture; the word alone in a list is `liveWord`, the accent's reds |
| `warning` | orange | orange | A notice's symbol only |

- `AccentColor` is in `Resources/Assets.xcassets`, with a deeper red for Increase Contrast in light. An accent chosen in System Settings replaces it, so nothing depends on it being red.
- A list's selected row is grey, in Up Next as in ⌘K. A row in the accent hides a picture's red line and makes the words on it faint.
- Fills: hover 6%, selected 10%, both doubled under Increase Contrast.
- Over video, text is white, secondary text white at 60% (88% under Increase Contrast).
- Words in the app's own colours keep at least 4.5:1 against their ground. The exception is the white word on a primary button in dark, at 3.6:1, where the system's own accents have 3.4 to 4. Secondary text is the system's grey: 3.9:1 in light, more in dark.

### Type

System text styles only, so weights and widths match the rest of the Mac. No letter-spacing, nothing under 10 pt, and tabular digits for anything that counts.

| Role | Style | Used for |
|---|---|---|
| `display` | Large Title, bold | A channel's name |
| `pageTitle` | Title 1, semibold | A video or playlist's title |
| `feedSection` | Title 2, bold | A day in the feed |
| `sectionTitle` | Title 3, semibold | A section on a page |
| `cardTitle`, `bodyEmphasis` | Body, semibold | Card titles, names |
| `body`, `reading` | Body | Text; `reading` has looser lines for descriptions |
| `cardMeta` | Callout | The line under a card's title |
| `control` | Callout, semibold | Labels on the player |
| `meta` | Subheadline | Dates, counts |
| `metaEmphasis` | Subheadline, semibold | Durations and counts on pictures, small headings |
| `badge` | Footnote, semibold | Durations on small pictures, keys |

### Space, corners and depth

- Spacing is 2, 4, 6, 8, 12, 16, 24, 32 or 48. A page's gutter is 24. Cards have two of their own: 20 between columns, and 10 from the picture to its title.
- Corners are 4 for chips, 6 for controls, 10 for cards, 14 for panels and the stage, all continuous.
- Depth has three levels: lift (a hovered item), float (over the page) and modal. Each is one shadow and a hairline edge.
- Glass and material are for floating controls. Content never sits on them.

### Motion

- Movement answers the person: springs that settle in about 0.3 s, with no bounce. Fades are 0.12 to 0.2 s, and leaving is faster than arriving.
- Things grow from 94% of their size, and buttons press to 98%, or the player's round ones to 92%.
- Nothing moves on its own, apart from a slow pulse while something loads and the ambient glow.
- With Reduce Motion on, every movement becomes a fade or a jump.

### Buttons

- `pageButtons()` and `primaryButton()` are the system's bordered capsules. A page has at most one primary button.
- `QuietButtonStyle` is for symbols: no ground until hovered.
- An icon-only button has a tooltip with its key, and an accessibility label.

## 3. Window

- **Sidebar:** Latest and Home, then Library (Watch Later, History), then Channels: the recent ones and All Channels. Symbols are one family of plain outlines in the accent.
- **Toolbar:** Back, the search field, and a few actions at the right. An item a page doesn't use is hidden, never removed (adding or removing one can put AppKit in a layout loop).
- **Title:** the window is named after the page, unless the page has its own heading. VoiceOver always gets a name.
- **⌘K** opens over a light scrim, 580 pt wide, with results in sections and the best match first. A first character narrows it: `>` commands, `@` channels, `?` a YouTube search.
- **Settings** has four panes: Playback, Channels, Your Data, Account. Each setting gets one line of explanation at most, with its control at the trailing edge.

## 4. Feed

- One grid for every list of videos. Cards come in four sizes (smallest width 240, 300, 360 or 440), and the columns share the width.
- A card is its picture, two lines of title and one line of avatar, channel, views and age. Card heights are fixed, so nothing moves when words or pictures arrive.
- On the picture: the duration, LIVE or a stack's "+N" at the bottom right, and a 3 pt red line for how far you got. A watched video has the full line and no tick.
- Several uploads from one channel in a day stack into one card, which opens in place.
- Day headers stick to the top and hold no controls.
- Hovering shows the ••• and, after 450 ms, a silent preview. Only the hovered card has anything extra, and hover never changes a card's size.
- The keyboard ring is the accent, 2.5 pt wide and 4 pt out from the picture. (The system's focus colour is the accent at half strength, which is lost beside a picture.) It scrolls the page only as far as it must.
- The arrows start where you are: on from the card they were last on, or at the first whole row in view when that card is out of sight.
- A page comes back as it was left: where it was scrolled, the card the arrows were on, the stacks opened in it and, by Back or Forward, the words that narrowed it.
- New videos never push the page while it's scrolled. A **New Videos** button offers them.
- A playlist is a numbered list of rows, 128 × 72 pictures, with Play All, Shuffle, Continue and Add All to Up Next above it.
- A channel page has its banner fading into the page, an 88 pt avatar over its edge, and the system's tabs: Videos, Live, Playlists, About.

## 5. Watching

- The video leads the page: 12 pt from the top, 14 pt corners, as large as leaves the title in view.
- Below it are the title, the actions, the description and the comments, in lines of 720 pt at most. On a wide window related videos make a second column; on a narrow one they follow.
- **Up next** is the only raised card.
- Clicking a card carries its picture, and its preview if one is playing, to the stage. The picture never goes black on the way.
- Full screen is the same picture growing to fill the display. Pinching fills the screen without its bars.

### Controls

The layout of the controls is settled. Don't rearrange it in passing.

- The scrubber has its own row. Below it volume, time and chapter are at the left; back 10, play and forward 10 are in the centre; speed, quality, audio language, captions, Floating Player and full screen are at the right.
- `PlayerControls` decides which controls each surface offers.
  - The mini picture and the Floating Player show play and skips, large enough to hit, and show them on hover.
  - When something is queued, their forward button is Next.
- Controls hide 2.5 s after the pointer rests, and stay while paused.
- The scrubber marks chapters and sponsor segments. With Differentiate Without Colour on, the segments are striped.
- The quality label says what is playing. A small sparkle means Premium's encoding.
- A notice over the picture (skipped, resumed, failed) is one line and goes by itself, with Undo where there is something to undo.

### Beside the page

- **Mini picture:** the video in a corner of the window, 320 pt wide, when you browse while it plays.
- **Floating Player:** over other apps and never taking their keys, except ⌃⌥Space, which moves it out of the way. Hold ⌥ to click through it. It lines up with screen edges and can tuck behind one.
- **Up Next:** a 360 × 480 popover. Rows drag, and move with ⌥↑ and ⌥↓. What YouTube won't play is passed over with a notice, and keeps its place.

## 6. Loading, empty and failed

- Show what was there last time at once, and replace it when the new answer comes.
- A skeleton appears only after 150 ms, and has the shape of what is coming.
- `PageMessage` is the one empty or failed page: a symbol, a title, a sentence or two in a 360 pt column, and two buttons at most. It has a compact size for panels.
- If a page already has content, a failure is a line above it (`InlineBanner`), never in its place.
- The app is for people signed in to YouTube. Until then the whole window is the sign-in, with the same steps as the sheet that signs in again. A session YouTube has stopped taking, or a Keychain that doesn’t answer, locks nobody out: what was kept stays, with Sign In Again or Try Again.
- Anything that removes or changes something can be undone with ⌘Z, and the menu names what it undoes. Ask first only when it can't be.

## 7. Words

- Plain and short: what happened, then what to do. No error codes and no exclamation marks.
- Commands are Title Case, as in Apple's menus. Sentences are for explanations.
- One name for one thing everywhere: Up Next, Watch Later, Floating Player, Audio Only.
- Say how many and how long, not "many" or "a while".

## 8. Keys

- `ShortcutCatalog` (in `Sources/TubeCore/KeyboardFirst.swift`) is the list the **?** sheet shows, and a test holds it to `AppCommand`.
- In the grid single letters act on the ringed or hovered card. While watching they are YouTube's own keys. A letter never means two things in one place.
- Bare keys are never menu equivalents, because they would take letters from text fields.
- Esc closes what is open; on a page it puts a notice away, then clears the ring. While watching it leaves full screen, then goes back to browsing.

## 9. Accessibility

- Every picture that does something has a label, a value and its menu's actions.
- Skips, failures and notices are announced.
- State is never shown by colour alone.
- Reduce Motion, Reduce Transparency, Increase Contrast and Differentiate Without Colour each change something, and are checked before a design is done.
- Captions follow the system's caption style.
