# Accessibility in Taiichi

> How everything Taiichi shows or sends to people stays usable for everyone who reads it.

Most of what Taiichi says to people is on its web pages: the Factory editor, the Project and Task pages, and the Run view with its Activity, Andons, Inspections, and Artifacts. People also read the flashes and error messages on those pages, the Notifications Taiichi posts to Slack, and the login emails. This guide treats accessibility as part of designing each of those, not a pass at the end.

One rule underlies the rest: **no piece of meaning travels only on a channel some readers can't perceive**, whether that is color, faintness, position, an icon, or motion. Three groups of readers make that concrete. Each is let down in a different way:

- **People with low vision or color vision deficiency** can see the page but can't rely on color or fine contrast. Color vision deficiency affects about 1 in 12 men ([National Eye Institute](https://www.nei.nih.gov/learn-about-eye-health/eye-conditions-and-diseases/color-blindness)).
- **Screen reader and braille display users** move through the page by its structure: headings, landmarks, links, form labels, and live regions. They perceive neither color nor visual layout.
- **Keyboard users** reach everything with Tab, Enter, Space, and the arrow keys, and need to see where focus is.

## The standard: WCAG 2.2, Level AA

Taiichi's pages aim to meet the [Web Content Accessibility Guidelines (WCAG) 2.2](https://www.w3.org/TR/WCAG22/) at Level AA. WCAG is the W3C's standard for web accessibility. Each success criterion is a testable statement, and Level AA includes every Level A criterion. The rules in this guide apply WCAG to Taiichi's pages, and each section names the criteria it serves. Where this guide and WCAG disagree, WCAG wins, and this guide is corrected.

These are the criteria Taiichi's pages meet most often:

- **Perceivable:** 1.1.1 Non-text Content, 1.3.1 Info and Relationships, 1.4.1 Use of Color, 1.4.3 Contrast (Minimum), 1.4.4 Resize Text, 1.4.10 Reflow, 1.4.11 Non-text Contrast.
- **Operable:** 2.1.1 Keyboard, 2.2.1 Timing Adjustable, 2.3.1 Three Flashes or Below Threshold, 2.4.2 Page Titled, 2.4.3 Focus Order, 2.4.6 Headings and Labels, 2.4.7 Focus Visible, 2.4.11 Focus Not Obscured (Minimum), 2.5.8 Target Size (Minimum).
- **Understandable:** 3.3.1 Error Identification, 3.3.2 Labels or Instructions.
- **Robust:** 4.1.2 Name, Role, Value, 4.1.3 Status Messages.

Taiichi also meets two Level AAA criteria, because its pages need nothing that conflicts with them:

- **2.2.3 No Timing:** nothing a person does has a time limit, so there is no limit to adjust.
- **2.3.3 Animation from Interactions:** animation stops when the reader's system asks for reduced motion.

The W3C advises against requiring all of Level AAA for a whole site, because some content can't meet every AAA criterion. Taiichi adds an AAA criterion here when its pages can keep it.

[Understanding WCAG 2.2](https://www.w3.org/WAI/WCAG22/Understanding/) explains each criterion, with its intent and the techniques that meet it.

## Color and faintness add to the words; they never replace them

*WCAG 1.4.1, 1.4.3, 1.4.11.*

- **Every styled state also has a word that carries its meaning alone.** Color only makes it quicker to spot. A Run's badge reads `active`, `completed`, or `scrapped`, and the color follows the word. An Operation's disposition badge says the disposition. A red badge with no text, or a colored dot, is not enough.
- **For a screen reader, a color is not hard to tell apart: it isn't there at all.** A class such as `badge-error` reaches nobody who can't see it.
- **Red against green is never the only difference** between two states. Use different words, icons, or positions as well.
- **Use daisyUI's semantic colors** (`base-content`, `primary`, `success`, `warning`, `error`, and the rest), never fixed hex values. `assets/css/app.css` defines them for both the light and the dark theme, so a page works in either without extra work. A new color goes into both themes, and its text keeps at least a 4.5:1 contrast ratio against its background in each ([WCAG 2.2, 1.4.3](https://www.w3.org/TR/WCAG22/#contrast-minimum)).
- **Controls and states need contrast too.** A button's border, a form field's edge, a focus ring, and an icon that is the only sign of a state keep at least 3:1 against what is next to them ([WCAG 2.2, 1.4.11](https://www.w3.org/TR/WCAG22/#non-text-contrast)).
- **Faint text lowers contrast.** The pages dim secondary text with `opacity-60` or `opacity-70`. Use it only on text that is already secondary, such as a timestamp beside what it dates or a label above a value. Faintness itself must never be what tells the reader something matters less or is disabled. Unverified: whether every dimmed text in the current pages meets 4.5:1 in both themes. Check a new one before relying on it.

## Structure the page so it can be read in order

*WCAG 1.1.1, 1.3.1, 1.4.4, 1.4.10, 2.4.2, 2.4.6, 3.3.1, 3.3.2, 4.1.2.*

- **Every page has a title that names it**, set with `page_title`, such as "Edit" and the Factory's name. The title is the first thing a screen reader says on arrival.
- **Use the element that means what you mean.** A link (`<.link>`) goes somewhere; a `<button>` does something. Lists are `<ul>` or `<ol>`, pairs of name and value are `<dl>`, code and paths are `<code>`. A `<div>` with `phx-click` is reachable by neither a keyboard nor a screen reader.
- **Each page has one `<h1>`**, from `<.header>`, and headings below it go down a level at a time. Screen reader users jump between headings to find their way, so a heading is chosen for its place in the outline, not for its size.
- **Every form field has a label.** `<.input>` from `core_components.ex` gives it one and ties its errors to it; use it rather than a bare `<input>`.
- **An icon carries no meaning alone.** Heroicons are decoration beside a word, such as the stop icon in the "Stop" button. An icon-only button needs an `aria-label` that names its action. Decorative characters, such as the `→` on the login buttons, get `aria-hidden="true"`.
- **Pages work at 200% text size and at 320 CSS pixels wide** without losing content or needing to scroll sideways. A diff or a long path may scroll inside its own box; the page around it does not.
- **Text an Agent wrote is shown as written.** Artifacts are rendered from Markdown, so their headings and lists keep their structure for a screen reader. A diff and the drafts at an Inspection are plain text in a `<pre>`; a `<pre>` that scrolls has `tabindex="0"`, so a keyboard can scroll it.

## Changes that arrive without a page load

*WCAG 4.1.3.*

LiveView changes a page while the reader is on it. A sighted reader sees the change; a screen reader says nothing unless the change is in a live region.

- **Announce a change the reader must act on, and only that.** An Andon and a failure use `role="alert"`, which interrupts. "The Agent is working" and similar news use `role="status"`, which waits its turn. Flashes are in an `aria-live="polite"` region in `Layouts`.
- **Don't make a stream of updates a live region.** An Agent's Activity can change many times a minute, and reading each change aloud would bury everything else. The reader goes to it when they choose.
- **Move focus only when the reader asked for the change.** After a person completes an Operation, focus can go to the Current Station section, which has `tabindex="-1"` for that. A change the server pushed, such as an Agent finishing, does not move focus.
- **A loading state says what is loading, in words.** "Loading the diff" sits beside its spinner, and the spinner has `aria-hidden="true"`.

## Keyboard and focus

*WCAG 2.1.1, 2.4.3, 2.4.7, 2.4.11, 2.5.8.*

- **Everything works from the keyboard**, with no mouse-only path. That holds as long as actions are links, buttons and form fields.
- **Focus is always visible.** Don't remove the focus outline from anything a keyboard can reach unless something else shows focus as clearly. `outline-none` belongs only on an element that is not interactive and receives focus from code, such as the Current Station section.
- **Focus moves in reading order.** Don't set a positive `tabindex`.
- **Focus is never hidden** behind a sticky header or a flash.
- **Targets are at least 24 by 24 CSS pixels**, or have that much space around them ([WCAG 2.2, 2.5.8](https://www.w3.org/TR/WCAG22/#target-size-minimum)). daisyUI's `btn-xs` and small icon buttons are the ones to check.

## Motion and timing

*WCAG 2.2.1, 2.3.1; AAA 2.2.3, 2.3.3.*

- **Animation is optional.** Motion distracts, can cause discomfort for readers sensitive to it, and adds nothing a word can't say. Put animation behind Tailwind's `motion-safe:` variant, as the reconnecting icon in `Layouts` does with `motion-safe:animate-spin`, so it stops when the reader's system asks for reduced motion. Unverified: whether daisyUI's `loading` spinners stop under reduced motion. They are always paired with words, so they carry no meaning alone either way.
- **Never flash.** Nothing on a page blinks or flashes more than three times a second ([WCAG 2.2, 2.3.1](https://www.w3.org/TR/WCAG22/#three-flashes-or-below-threshold)).
- **Nothing a person is doing times out.** An Inspection waits for the person, and an Andon waits until someone handles it. Don't add a time limit to a form. This is AAA criterion 2.2.3, which goes beyond AA's 2.2.1: no limit at all, not just one the reader can extend.

## What Taiichi writes for people elsewhere

- **An error message says what happened and what to do, in words.** An Andon names the cause, such as "The program `claude` was not found." A flash names what failed. No message depends on its styling to make sense.
- **Slack Notifications carry their meaning in text**: the event, the Task, and the Project, in plain words, with Slack's formatting turned off. Don't add an emoji or a colored attachment as the only sign of what happened.
- **An email reads correctly as plain text.** Its meaning is in its words, not in its layout or images.

## Where this is enforced

`core_components.ex` and `Layouts` are where most markup comes from, so most of these rules live there: `<.input>` labels its fields, `<.flash>` has `role="alert"`, and the flash group is a live region. LiveView tests check that a state's word or element is present, not only its class. For example, a Run's status is checked by its text, not by `badge-success`.

## Known gaps

- The theme toggle's three buttons hold only icons and have no `aria-label`, so a screen reader can't name them.
