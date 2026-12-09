### Removed

- **Dead code after the stratified-sampling coverage work.** The catch-up sweep in `DatasetMaterializer.apportion` could not run after the budget cap from #3393; the largest-remainder pass always spends the whole budget. The unused setter on `AssignmentRequirement.requirementSpec` is gone too; the getter stays. No change in behaviour, schema or JSON shape.
