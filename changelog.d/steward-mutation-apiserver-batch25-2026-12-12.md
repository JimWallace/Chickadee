### Changed

- **Tests for APIServer mutation survivors (batch 25).** New tests pin how one student dashboard row is built: each action gate (Edit, Upload, Reset) reads its own inputs, any one action removes the dash from the Actions cell, a preview row is open for staff and closed for a student, only a closed row with an extension reads "extended", and a row opens at its open date. A new test also pins that a row shows only the class records that the student holds. No behaviour changes.
