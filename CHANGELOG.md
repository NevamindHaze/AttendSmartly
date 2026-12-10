# Changelog

Builds are published to the SideStore source as version `1.0.<build number>`.

## December 2026: combined course attendance

- The Subjects list shows a combined percentage for subjects that share a first word, such as all the VCP-II labs, above the individual subjects.

## December 2026: sync with Android core v4

- Log attended events (fests, hackathons, OD). Classes they overlap are marked Event Attended, which counts neither for nor against attendance. Manual marks are kept unless you choose to overwrite them, and deleting or moving an event puts untouched classes back.
- Date-wise attendance report in Analytics with subject and status filters, plus CSV export for all subjects or one (also in Subject details and Settings).
- Class reminders skip holidays, events and classes already marked.
- Backups carry events and Android's multi-day holidays, and restoring no longer merges subjects that share a name but differ in type (for example a Lecture and a Lab).

## October 2026: first iOS release

- Native SwiftUI app with SwiftData storage (iOS 17+).
- Home: greeting with profile photo, overall attendance, goal progress, quick stats and today's classes with per-unit marking.
- Subjects: add, edit, archive and delete, with a percentage, goal bar and safe-bunk verdict for each.
- Timetable: weekly day picker, class editor with rooms, teachers, units and date ranges.
- Any-date attendance, extra classes, cancelling and rescheduling.
- History with editing, and adding past classes.
- Analytics: overall ring, best and weakest subject, subject ranking, per-subject bars and weekly trend.
- Holidays, semester tracking and weekly class reminders.
- JSON backup import and export, compatible with the Android app; merging no longer duplicates subjects.
- Pastel design in light mode and jewel tones in dark mode; custom app icon.
- Unit tests and GitHub Actions CI that publishes each build to a SideStore source.

The original Android app's history is on the [`android-archive`](https://github.com/NevamindHaze/AttendSmartly/tree/android-archive) branch.
