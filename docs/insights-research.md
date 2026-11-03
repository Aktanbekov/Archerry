# What we can tell an archer from where the arrows land

The Insights tab sees only two things per arrow: where it landed on the face
(in cm from the centre, once the archer has marked the target) and when it
was shot (its time on the video). This note records what that supports, the
sources behind each insight, and what we deliberately do not claim.

Researched 2026-10-31, about 15 minutes. Most coaching sources are articles
and forums rather than controlled studies; where the evidence is thin the app
says "may" and gives the number, not a diagnosis.

## What we show and why

### 1. Where the group sits: sight correction (or aim note)

- Park's Bow International feature "Shift Your Sights" found archers at the
  2013 World Cup and World Championships gave away about three points per 36
  arrows to sight settings. He advises judging the group centre over several
  arrows, not after each one, leaving out a clearly bad arrow, and plotting
  every end.
- Park (2021, Proc. IMechE Part P, "The impact of off-centred groups on an
  archer's score") models the same thing with Monte Carlo: the centroid of a
  3 or 6 arrow end is a noisy estimate, so correcting part of the error each
  end beats correcting all of it.
- Arrowdex, Artemis and NockPoint all lead with group centre plus a sight
  adjustment, so archers expect this.

What we do: pool the hits from the last 5 sessions on the same face size as
the latest one (face size stands in for distance, which we do not know).
When a centre is off but too uncertain to call, the app says "No clear sight
change yet" and which axis needs more arrows; when it does call a move, it
adds "Move part of the way, then check the next end", following Park.
An axis gets a correction only when the centre is both outside the existing
dead zone (2.5% of the face diameter, as `SessionGroup` uses) and more than
two standard errors from the middle, so a handful of arrows cannot move the
sight. Misses are left out, as in `SessionGroup`. The sight follows the
arrow (group low and right: move the sight down and right). For Barebow and
Traditional, which have no sight, the same offset becomes an aim note in the
opposite direction.

Not claimed: how many clicks or millimetres to move. That depends on the
sight, the distance and the arrow speed, none of which we know.

### 2. Group size over time

- Extreme spread (our "widest spread") is set by only two arrows and is the
  measure most sensitive to one stray. Mean radius uses every arrow and
  settles with far fewer shots (Leslie 1993, summarised on Ballistipedia;
  Precision Rifle Blog's statistics series; a 2025 ammunition study found
  mean radius stable from about 9 shots). Over 150 rifle groups, extreme
  spread averaged about 2.75 times mean radius.
- Park and Dall's analysis of over 220,000 archery shots found arrow
  positions fit a Rayleigh distribution, the circular normal that makes
  mean radius the natural measure.

What we do: chart mean radius (primary) and widest spread per session, on
sessions with at least 3 hits on the latest face size, and call a trend only
when the fitted line moves more than 15% across the last 10 sessions.

### 3. Group shape: wide or tall

- Coaching sources agree on separating the axes. Left-right spread is most
  often put down to bow-hand torque or grip tension and to the release
  (plucking, string-hand movement). Up-down spread is put down to anchor and
  head position, nock fit and nock height, creeping before the release and
  bow-arm pressure. (Bowhunter "high/low groups", Archery360 recurve form
  mistakes, World Archery's common recurve mistakes, CCSF archery error
  chart.)
- Arrow spine problems usually show left-right on a recurve.

What we do: the standard deviation across and up of each session's hits
about that session's own centre, pooled, so that sight moves between
sessions do not count as spread. We say "wide" or "tall" only when one axis
is at least 1.35 times the other with at least 15 hits, and list the causes
as possibilities.

Not claimed: which cause it is. A camera that is not square to the face
also stretches one axis, and landings the tracker projected from the end of
the flight (see data quality) are less certain than seen ones.

### 4. Estimated score

Mean arrow value on a full 10-ring face, ring width = face radius / 10, an
arrow on a line taking the higher ring, misses 0. Always labelled
"estimated": the face may be a reduced or triple-spot face, the arrow's
own thickness is ignored, and the landing is the tracker's point.

### 5. Late-session fade

- Fatigue studies are mixed: after a fatigue protocol bow sway rose in all
  12 archers (more in less skilled ones) but scores did not change
  significantly (Konstanz ISBS proceedings); bow-arm deltoid fatigue
  persists between arrows (ECSS 2012); a raised heart rate did not hurt
  compound shots (Lankford and Higginson).

What we do: for sessions with at least 12 hits, the mean radius of the
second half about its own centre against the first half's, pooled across
sessions after scaling to the face. We report it as an observation ("your
groups opened up in the second half") and call it fatigue only as one
possibility. Under 15% either way is "held steady".

### 6. Tempo

- Callaway, Wiedlack and Heller (2017, J Sports Sci) found pre-shot time,
  aiming time, follow-through, arrow speed and clicker-to-release variation
  together explained only 7.7% of shot-to-shot score variation at 18 m.
  Coaching material (USA Archery's shot cycle, World Archery's "keep your
  rhythm") values a repeatable sequence over a target time.

What we do: the median time between arrows within a session, with gaps under
2 s or over 90 s left out (doubles and end breaks), and the middle half of
the gaps as "most arrows 18 to 30 s apart". Only with 20 or more gaps do we
compare arrows shot quicker than usual against the rest, and we say "no
clear link" unless one lands at least 20% farther from the group.

Not claimed: aiming time or hold time. The video shows when the arrow left,
not when the draw or the aim began, so the gap includes nocking and setup.
Tempo also assumes one archer in the video: with several on the line
(session1.mp4 has arrows about 4 s apart) the gaps mix their shots.

### 7. Fliers

An arrow more than twice the session's mean radius from its group centre.
For a Rayleigh group about 4.3% of arrows (1 in 23) land that far by chance
alone (P = e^-π), so we compare the count with that rather than calling every
far arrow a mistake. Sessions need 6 hits to have a group to measure from.

### 8. Practice volume

Arrows per week over the last 8 weeks, from every analysed session (a
target mark is not needed to count arrows; excluded shots are left out where
a mark exists).

### 9. Data quality

The share of landings the tracker saw, rather than projected from the end
of the flight, shown as a footnote. From behind the archer an arrow is
end-on in the target and is usually projected.

## What we deliberately do not claim

- A cause for any pattern. Every cause is "may" and comes from coaching
  practice, not from our data.
- Sight clicks, distances, arrow speed or bow tuning advice.
- Aiming or hold time, draw length, or anything about form we cannot see.
- That a trend is real when it is inside the noise: each insight has a
  minimum number of arrows or sessions, says "based on N arrows from M
  sessions", and shows "Not enough arrows yet" below its threshold.
- Comparisons across face sizes for anything in centimetres.

## Known limits

- An uploaded session is dated when it was added, not when it was filmed,
  so weekly volume and trend dates are only right for recordings and fresh
  uploads.
- One `TargetMark` circle assumes the face is seen head-on.

## Sources

- J. Park, "Shift Your Sights", Bow International: https://www.bow-international.com/?p=1609
- J. L. Park (2021), "The impact of off-centred groups on an archer's score", Proc. IMechE Part P 235(2) 147-153: https://www.sponet.de/sponet/Record/4071385?lng=en
- J. Park and I. Dall, "Shot distribution in target archery with application to arrow selection": https://www.ebsco.com/articles/sports-and-leisure/370ead41-c226-51fe-8dbe-e65e0e8b0105/shot-distribution-in-target-archery-with-application-to-arrow-selection
- A. Callaway, J. Wiedlack, M. Heller (2017), "Identification of temporal factors related to shot performance for indoor recurve archery", J Sports Sci 35(12): https://eprints.bournemouth.ac.uk/34872/
- Kim et al. (2025), "Bow stability and postural sway during aiming and shooting in elite compound archery": https://research.knu.ac.kr/en/publications/bow-stability-and-postural-sway-during-aiming-and-shooting-in-eli/
- Postural adjustments preceding string release in trained archers (2024 preprint): https://arxiv.org/pdf/2402.12389
- Fatigue and bow sway, ISBS proceedings: https://ojs.ub.uni-konstanz.de/cpa/article/view/2571
- Acute and persisting fatigue effects in bow arm musculature (ECSS 2012): https://www.sponet.de/sponet/Record/4029794?lng=en
- Lankford and Higginson, fatigue and heart rate in archery: https://digitalcommons.wku.edu/ijesab/vol8/iss4/59
- Bowhunter, high/low groups: https://www.bowhunter.com/editorial/shootingtips_highlow_groups052010/183428
- Archery360, recurve form mistakes: https://archery360.com/?p=99159
- World Archery, 9 common recurve mistakes: https://worldarchery.org/news/149488/9-common-recurve-archery-mistakes-and-how-fix-them
- CCSF archery error chart: https://fog.ccsf.edu/~tkobayas/archery/ArchErr.pdf
- Mean radius vs extreme spread: https://precisionrifleblog.com/2020/12/12/measuring-group-size-statistics-for-shooters/ and https://ballistipedia.com/wiki/Leslie_1993/
- Arrowdex listing: https://play.google.com/store/apps/details?id=dev.pott.arrowlab
- NockPoint listing: https://apps.apple.com/pg/app/nockpoint/id6762536614
