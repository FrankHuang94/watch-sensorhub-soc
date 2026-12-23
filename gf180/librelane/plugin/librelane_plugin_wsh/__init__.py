# Copyright 2026 WSH-1 contributors
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
"""WSH-1's own LibreLane steps (found through PYTHONPATH, see gf180/run_layout.sh)."""

from pathlib import Path

from librelane.steps import Step
from librelane.steps.openroad import ResizerStep, dpl_variables

GF180 = Path(__file__).resolve().parents[3]


@Step.factory.register()
class PadDrivers(ResizerStep):
    """Strengthens the buffers in front of the pads (input edges must stay below 1 ns)."""

    id = "WSH.PadDrivers"
    name = "Strengthen Pad Drivers"
    config_vars = ResizerStep.config_vars + dpl_variables

    def get_script_path(self):
        return str(GF180 / "pad_drivers.tcl")


@Step.factory.register()
class CheckPadDrivers(PadDrivers):
    """Reloads the design and fails if a pad's input edge is over the limit at any corner."""

    id = "WSH.CheckPadDrivers"
    name = "Check Pad Drivers"
    outputs = []

    def run(self, state_in, **kwargs):
        kwargs, env = self.extract_env(kwargs)
        env["PAD_CHECK"] = "1"
        return super().run(state_in, env=env, **kwargs)
