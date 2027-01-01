// Link one non-allocated note into the final executable.
// Example application requirements, not a list of CPU capabilities.
.section .note.lm.isa,"",@note
.balign 4
.long 3, .Lend - .Ldesc, 1
.asciz "LM"
.balign 4
.Ldesc:
.long 1
.asciz "zicond@1.0"
.asciz "zilx@0.9:lxsb"
.asciz "zilx@0.9:lxsw"
.asciz "p@0.61:padd.h"
.asciz "p@0.61:pmulh.h"
.asciz "p@0.61:psrli.h"
.asciz "p@0.61:sati"
.asciz "p@0.61:pack"
.Lend:
.balign 4
