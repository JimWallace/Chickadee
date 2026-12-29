### Fixed

- **A kernel rebuild gives the same bytes again (#3594).** The build now writes the package list of each kernel environment and the logo map of each kernel spec in a fixed order. Before, the order changed from run to run, and the `revendor` check failed on every pull request that changed the kernel inputs. The committed kernels change once, in this order only.
