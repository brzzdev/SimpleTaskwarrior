# Date input fixtures

`just fixtures` records what `task` 3.6 stores for each line of `inputs`, under each fixture's
`taskrc` and in each of its `zones`, into `expected`: the zone, the second the input was added in,
the input, and the stored value, which is empty where `task` refused the input. `DateInputTests`
reads every input back through `DateInput` and expects the same result, except where the app departs
from the CLI:

- **Holidays.** `easter`, `eastermonday`, `goodfriday`, `ascension`, `pentecost`, `midsommar`,
  `midsommarafton` and `juhannus` are refused rather than resolved.
- **Booleans.** `true`, `false`, comparisons and logic in an expression are refused. The CLI turns a
  boolean into the date 0 or 1, which it refuses too, unless more arithmetic follows.
- **Repeated text.** Text multiplied past 4096 bytes, or by a negative count, fails the evaluation
  and falls back to reading the input as a plain date. The CLI builds it, or loops without end.
- **UDA defaults.** A date or duration `uda.<name>.default`, such as `tomorrow`, resolves to a real
  value when a task is created. The CLI stores the text, which `task export` then drops. The write
  fixtures cover this (`../WriteFixtures/README.md`), since the planner applies defaults.
- **12-hour times.** Not ported yet: `task` 3.6 reads `i` and `I` in a `dateformat` as a 12-hour
  clock's hour and `p` as AM or PM, where the app, like `task` 3.5, reads them as literal letters. No
  fixture's `dateformat` uses them.
