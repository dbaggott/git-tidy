- A branch kept because its upstream is gone now names the open GitHub PR
  its tip heads, when there is one: `kept <branch> (upstream gone; heads
  open PR <url>)`. That happens when the work was pushed under another
  name; such a branch no longer counts toward a multi-repo run's "needs
  attention" summary, since its work is in review.
