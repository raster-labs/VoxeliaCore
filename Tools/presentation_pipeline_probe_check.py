# SPDX-License-Identifier: MIT
"""Independent acceptance of complete actual-positive native witness records."""
import math

def errors(record):
    if not isinstance(record, dict): return ['pipeline witness missing']
    failures = []
    modes = record.get('modes')
    if not isinstance(modes, list) or len(modes) != 3: return ['three ordered modes required']
    expected_modes = ['serial-positive', 'bounded2-positive', 'serial-positive-confirm']
    identities = []
    hosts = []
    for mode, expected, bound in zip(modes, expected_modes, [1, 2, 1]):
        if not isinstance(mode, dict): return ['pipeline mode is not an object']
        if mode.get('mode') != expected or mode.get('status') != 'passed': failures.append('pipeline mode failed')
        for key, expected_value in [('submitted', 48), ('maximumPendingPositive', bound), ('sourcePublications', 1),
                                   ('recordedFrames', 49), ('terminalReservations', 0), ('terminalResidentBytes', 0),
                                   ('terminalSourceAllocations', 0), ('terminalObservers', 0), ('omittedObservers', 0)]:
            if type(mode.get(key)) is not int or mode[key] != expected_value: failures.append('pipeline bound differs: ' + key)
        for key in ['allResultBindingsMatched', 'allTransientAllocationsReleased', 'reservationBytesBalanced']:
            if mode.get(key) is not True: failures.append('pipeline resource/binding differs: ' + key)
        if type(mode.get('idleBurstCount')) is not int or mode['idleBurstCount'] not in (0, 4):
            failures.append('idle burst control differs')
        if mode.get('warmupEvidence') != ('onGlass' if 'phaseIndex' in mode else 'scheduled'):
            failures.append('phase warmup evidence differs')
        if 'phaseIndex' in mode:
            if type(mode['phaseIndex']) is not int or mode['phaseIndex'] not in range(4):
                failures.append('phase control differs')
            phase_times = [mode.get('phaseRequestedTime'), mode.get('phaseEntryTime')]
            if not all(type(t) in (int, float) and math.isfinite(t) and t > 0 for t in phase_times):
                failures.append('phase timing missing')
            elif phase_times[1] < phase_times[0]: failures.append('phase entry preceded requested opportunity')
        minimum = mode.get('hostMinimumRefreshInterval')
        maximum = mode.get('hostMaximumRefreshInterval')
        valid_cadence = all(type(v) in (float, int) and math.isfinite(v) and v > 0 for v in [minimum, maximum])
        if not valid_cadence or maximum < minimum: failures.append('host cadence missing')
        for key in ['hostScreenNumber', 'hostMaximumFramesPerSecond']:
            if type(mode.get(key)) is not int or mode[key] <= 0: failures.append('host identity/rate missing: ' + key)
        duration = mode.get('minimumPresentationDurationNanoseconds')
        fps = mode.get('hostMaximumFramesPerSecond')
        valid_host = valid_cadence and type(fps) is int and fps > 0
        if type(duration) is not int or not valid_host or duration != (math.ceil(max(maximum, 1 / fps) * 1_000_000_000) if bound == 2 else 0):
            failures.append('paced duration differs from exact host')
        if mode.get('immediateOpportunityCallback') is not (bound == 2): failures.append('early opportunity control missing')
        hosts.append((mode.get('hostScreenNumber'), mode.get('hostMaximumFramesPerSecond'), minimum, maximum))
        frames = mode.get('positives')
        if not isinstance(frames, list) or len(frames) != 48: failures.append('complete actual coverage missing'); continue
        previous = 0
        for index, frame in enumerate(frames):
            if not isinstance(frame, dict): failures.append('actual frame missing'); continue
            if frame.get('index') != index or frame.get('generation') != index + 2: failures.append('generation binding differs')
            instant = frame.get('instant')
            if type(instant) is not int or instant <= previous: failures.append('actual times not strictly monotonic')
            else: previous = instant
        identity = mode.get('finalRequestIdentity')
        if not isinstance(identity, str) or len(identity) != 64: failures.append('final request identity missing')
        identities.append((identity, mode.get('finalCentre'), mode.get('finalWidth')))
    if len(set(hosts)) != 1: failures.append('mode host cadence differs')
    if len(set(identities)) != 1: failures.append('mode final requests differ')
    if record.get('displaySync') is not True: failures.append('vsync differs')
    if type(record.get('columns')) is not int or record['columns'] <= 0: failures.append('viewport missing')
    if type(record.get('rows')) is not int or record['rows'] <= 0: failures.append('viewport missing')
    if record.get('error'): failures.append('host error')
    return failures
