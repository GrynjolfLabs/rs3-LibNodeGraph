# A type group lets any pins adopt one concrete tag

Select has to pass a number, a string, or a coord through one node. An output tagged any can only feed an input tagged any, so it cannot land on those pins. Mode cannot retag a pin either. The same pin name keeps its data type across modes so a surviving wire stays legal, and a fixed list of modes would have to name every tag a consumer invents.

A data pin tagged any may set `typeGroup`. Pins on the same node that share that name adopt one concrete tag together. The first concrete connection sets it, including a connection from an unset output into a typed input. A different tag is refused. Clearing the last connection in the group clears the tag. The adopted tag is not written into the save. Deserialize connects the wires, and the group fills in again from them. A pin with no type group is unchanged. An any output still connects only to an any input.

## Consequences

Connect and the editor use the adopted tag for a grouped pin and the declared tag for every other pin. Until the group has a tag, its inputs have no literal. After it has one, an unconnected input uses the empty value for that tag, and a new tag or a cleared group drops those literals.
