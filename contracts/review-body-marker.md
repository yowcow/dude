# Review-body marker

`body-only:<url>`, where `<url>` is a GitHub review URL ending in `#pullrequestreview-<id>`, names that review's body alone. GitHub gives a review body no URL of its own, and the plain review URL also names the review's inline threads.

- `tools/next-review-items.sh` prints every review-body item in this form. Its caller passes the item on unchanged and records it unchanged in the script's `handled` lines.
- A reader takes the body where it makes a claim and reads none of the review's inline threads. Threads arrive as their own `#discussion_r<id>` URLs after the script's filter; read again through the review, a thread whose last comment is the viewer's is answered a second time.
- The marker is not part of the URL. Removing the leading `body-only:` gives the URL, and every link passed onward, a reply's link to its source included, is that URL.
  - A marker inside the URL (an invented fragment, a query parameter) would reach that source link, and the script's answered check, which looks for the plain URL in the viewer's comments, would never match it.
