### Fixed

- **Plain error text in page scripts.** The notebook submit, upload and save,
  the multipart upload forms and the staff editors no longer show an HTTP
  status code, a parser or browser exception, or a raw response body when a
  request fails. They show the server's reason, or a sentence that says what
  to do, and log the status to the browser console
  (`ChickadeeUI.errorMessage`, UI audit #3424 finding 5).
