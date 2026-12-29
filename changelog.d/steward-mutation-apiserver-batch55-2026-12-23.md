### Changed

- **Tests for APIServer mutation survivors (batch 55).** New tests check the two middlewares that set cross-origin isolation and long-lived caching. The notebook, workbench and validate pages are isolated only on their own route shapes, a query string does not hide them, and the workbench is not isolated when isolation is off. A versioned asset is cached for a year on a `HEAD` request and on a `304` answer, but not on a `POST` or an error, and the asset extension check ignores case. No behaviour changes.
