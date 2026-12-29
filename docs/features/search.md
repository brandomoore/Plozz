# Search

**Goal:** Find a movie by its studio, even when the studio isn't in the title.

**Route:** Open the main Search page, not Settings or Live TV search.
Use a studio credited on a movie in an enabled library.

**Check:** Enter the studio name. Look for the movie in Top Results and Movies.
Open it, confirm the title and playable source, then go back. The query and
movie should still be there. Repeat with a hidden library and check that it
doesn't supply a playable copy.

**iPhone fixture:** `SearchKeyboardInteractionTests/testStudioOpensCreditedMovieWithoutTitleMatchAndKeepsQueryOnReturn`

**Watch for:** A discovery result isn't proof of library access. Studio credits
come from enabled libraries. [Shared search rules](../../Sources/FeatureSearchCore/)
cover ranking, filtering and merging across sources.
