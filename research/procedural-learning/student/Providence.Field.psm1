#requires -Version 7.4
# Providence: incremental reflection-based structural perception over canonical CLR referents.
# This module does not claim acoustic, linguistic, or causal discoveries from a graph join.

using namespace System.Collections.Generic
using namespace System.Reflection

# One declaration a supplier compiled. The contract's identity and revision, the digests of its
# declaring source and image, and the public surface the contract describes. The supplier is the
# digest of the compiler.
class ProvidenceRealization {
    [string] $Name
    [guid] $Semantic
    [guid] $Revision
    [guid] $Predecessor
    [string] $Supplier
    [string] $Source
    [string] $Artifact
    [string[]] $Surface
    [type] $Type
    [string] Key() { return 'REALIZE/'+$this.Name+'@'+$this.Semantic+'/'+$this.Revision }

    # The same lines that New-ProvidenceRealization writes from the contract. A cast to string
    # would depend on which other types the process has loaded.
    static [string[]] Describe([type] $type) {
        $lines = [List[string]]::new()
        foreach ($field in $type.GetFields([BindingFlags]'Public,Instance,Static,DeclaredOnly')) {
            $lines.Add($(if ($field.IsStatic) { 'static ' } else { '' })+$field.FieldType.ToString()+' '+$field.Name)
        }
        foreach ($method in $type.GetMethods([BindingFlags]'Public,Instance,Static,DeclaredOnly')) {
            $arguments = foreach ($parameter in $method.GetParameters()) { $parameter.ParameterType.ToString() }
            $lines.Add($(if ($method.IsStatic) { 'static ' } else { '' })+$method.ReturnType.ToString()+' '+$method.Name+'('+($arguments -join ',')+')')
        }
        foreach ($property in $type.GetProperties([BindingFlags]'Public,Instance,Static,DeclaredOnly')) { $lines.Add('property '+$property.Name) }
        $lines.Sort([StringComparer]::Ordinal)
        return $lines.ToArray()
    }
}
class ProvidenceBearing {
    [object] $Owner
    [object] $Referent
    [string] $OwnerKey
    [string] $ReferentKey
    [string] $CapabilityKey
    [string] $SourceFamily
    [DateTime] $ObservedAt
    [bool] $Valid = $true
    # False for a recorded conclusion until its operation reproduces it over the live evidence.
    [bool] $Established = $true
}
class ProvidencePercept {
    [string] $Key
    [object] $Owner
    [object] $Referent
    [string] $OwnerKey
    [string] $ReferentKey
    [List[ProvidenceBearing]] $Bearings = [List[ProvidenceBearing]]::new()
    # Structural joins are observed evidence, not acquired linguistic percepts.
    [string] $Reliance = 'ObservedStructural'
    [bool] $Acquired = $false
    [long] $Version = 0
    [string] $Scope = 'Observed CLR reference identity in the current source graph'
    [void] Reconsider([Dictionary[string,ProvidenceCapability]] $capabilities) {
        $valid = 0
        foreach ($bearing in $this.Bearings) {
            $capability = $null
            if ($capabilities.TryGetValue($bearing.CapabilityKey,[ref]$capability) -and $capability.Valid) {
                $bearing.Valid = $true; $valid++
            } else { $bearing.Valid = $false }
        }
        $next = if ($valid -gt 0) { 'ObservedStructural' } else { 'Withdrawn' }
        if ($this.Reliance -cne $next) { $this.Reliance=$next; $this.Version++ }
    }
}
class ProvidenceDistinction {
    [string] $DeclaringType
    [string] $MemberName
    [int[]] $Partition
    [int] $DistinctValues
    [bool] $ReferenceIdentity
}
class ProvidenceReverieJudgment {
    [long] $Version
    [datetime] $ObservedAt
    [string] $Status
    [string[]] $CandidateKeys
    [string] $ResolutionCapability
    [ProvidenceDistinction[]] $Distinctions = @()
}
class ProvidenceReverie {
    [string] $Key
    [string] $OwnerKey
    [string] $MissingCapability
    [string] $Reason
    [string] $Status = 'Blocked'
    [type] $NeededType
    [object] $Owner
    [object] $Resolution
    [string] $ResolutionCapability
    # When set, only this observation answers. A path that leads to an object of the same type is
    # knowledge about the owner, and not an answer to what the observation shows.
    [string] $Observation = ''
    [long] $Version = 0
    [bool] Accepts([string] $operation) { return !$this.Observation -or $operation.StartsWith($this.Observation,[StringComparison]::Ordinal) }
    [ProvidencePercept[]] $Alternatives = @()
    [List[ProvidenceReverieJudgment]] $History = [List[ProvidenceReverieJudgment]]::new()

    # The live evidence gives another outcome than the recorded one. The journal keeps the earlier judgment.
    [void] Supersede([string] $key,[string] $operation) {
        $this.Status = 'Superseded'
        $this.Resolution = $null
        $this.ResolutionCapability = $operation
        $this.Version++
        $this.History.Add([ProvidenceReverieJudgment]@{
            Version = $this.Version
            ObservedAt = [datetime]::UtcNow
            Status = $this.Status
            CandidateKeys = @($key)
            ResolutionCapability = $operation
        })
    }

    hidden static [ProvidenceDistinction[]] CompareAlternatives([object[]] $alternatives,[string] $prefix,[int] $remainingDepth,[Dictionary[type,ProvidenceRealization]] $realized) {
        $surface = $alternatives[0].GetType()
        $distinctions = [List[ProvidenceDistinction]]::new()
        foreach ($member in [ProvidenceField]::Slots($surface,$realized)) {
            if (!$member.DeclaringType.Assembly.IsDynamic -and !$realized.ContainsKey($member.DeclaringType)) { continue }
            # SMA class properties are observed CLR slots. Skip collection slots:
            # two separately allocated vectors need not encode different evidence.
            $type = [ProvidenceField]::SlotType($member)
            if ($type -ne [string] -and [System.Collections.IEnumerable].IsAssignableFrom($type)) { continue }
            $partition = [int[]]::new($alternatives.Count)
            $references = $type -ne [string] -and !$type.IsValueType
            $reached = [object[]]::new($alternatives.Count)
            $values = if ($references) { [Dictionary[object,int]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance) }
                else { [Dictionary[object,int]]::new() }
            $complete = $true
            for ($i = 0; $i -lt $alternatives.Count; $i++) {
                $referent = $alternatives[$i]
                if (!$member.DeclaringType.IsInstanceOfType($referent)) {
                    $complete = $false
                    break
                }
                $value = $member.GetValue($referent)
                if ($null -eq $value -or ($references -and ($value -is [string] -or $value -is [ValueType] -or
                    $value -is [System.Collections.IEnumerable]))) {
                    $complete = $false
                    break
                }
                [int]$slot = 0
                if (!$values.TryGetValue($value,[ref]$slot)) {
                    $slot = $values.Count
                    $values.Add($value,$slot)
                }
                $partition[$i] = $slot
                $reached[$i] = $value
            }
            if ($complete) {
                $path = $prefix+$member.Name
                $distinctions.Add([ProvidenceDistinction]@{
                    DeclaringType = $member.DeclaringType.FullName
                    MemberName = $path
                    Partition = $partition
                    DistinctValues = $values.Count
                    ReferenceIdentity = $references
                })
                # Continue only where the competing observations actually lead
                # to different objects. A shared link cannot explain their split.
                if ($references -and $values.Count -gt 1 -and $remainingDepth -gt 1) {
                    $distinctions.AddRange([ProvidenceReverie]::CompareAlternatives($reached,$path+'.',$remainingDepth-1,$realized))
                }
            }
        }
        return $distinctions.ToArray()
    }

    [void] Reconsider([List[ProvidencePercept]] $relationships, [Dictionary[string,ProvidenceCapability]] $capabilities, [Dictionary[type,ProvidenceRealization]] $realized) {
        $candidates = [List[ProvidencePercept]]::new()
        $supported = [List[ProvidencePercept]]::new()
        $nextCapability = ''
        $unbound = $false
        $recorded = $false
        foreach ($relationship in $relationships) {
            if ($relationship.Referent) {
                if (!$this.NeededType.IsInstanceOfType($relationship.Referent)) { continue }
                if (!$this.Observation -or $relationship.Bearings.Exists({ param($bearing) $this.Accepts($bearing.CapabilityKey) })) { $candidates.Add($relationship) }
            }
            foreach ($bearing in $relationship.Bearings) {
                if (!$this.Accepts($bearing.CapabilityKey)) { continue }
                $operation = $null
                if ($capabilities.TryGetValue($bearing.CapabilityKey,[ref]$operation) -and $operation.Valid) {
                    if (!$relationship.Referent) {
                        if ($this.NeededType.IsAssignableFrom($operation.OutputType) -or
                            $operation.OutputType.IsAssignableFrom($this.NeededType)) { $unbound = $true }
                        continue
                    }
                    if (!$bearing.Established) { $recorded = $true; continue }
                    $supported.Add($relationship)
                    if (!$nextCapability) { $nextCapability = $operation.Key }
                    break
                }
            }
        }
        $this.Alternatives = $candidates.ToArray()
        $nextStatus = 'Blocked'
        $nextResolution = $null
        if ($unbound) {
            $nextStatus = 'Unbound'
        } elseif ($recorded) {
            $nextStatus = 'Recorded'
        } elseif ($supported.Count -eq 1) {
            $nextStatus = 'Resolved'
            $nextResolution = $supported[0].Referent
        } elseif ($supported.Count -gt 1) {
            $nextStatus = 'Ambiguous'
        }
        if (!$nextResolution) { $nextCapability = '' }
        $keys = [string[]]@($supported | ForEach-Object { $_.ReferentKey })
        if ($nextStatus -ceq $this.Status -and [object]::ReferenceEquals($nextResolution,$this.Resolution) -and
            $nextCapability -ceq $this.ResolutionCapability -and $this.History.Count -and
            [Linq.Enumerable]::SequenceEqual($keys,$this.History[-1].CandidateKeys)) { return }
        $this.Status = $nextStatus
        $this.Resolution = $nextResolution
        $this.ResolutionCapability = $nextCapability
        $this.Version++
        $judgment = [ProvidenceReverieJudgment]@{
            Version = $this.Version
            ObservedAt = [datetime]::UtcNow
            Status = $nextStatus
            CandidateKeys = $keys
            ResolutionCapability = $nextCapability
        }
        if ($nextStatus -ceq 'Ambiguous') {
            # As in collision-driven refinement, actual competing observations
            # expose which existing distinctions could matter. This is evidence
            # for another investigation, not a selection of the correct referent.
            foreach ($prior in $this.History) {
                if ($prior.Distinctions.Length -and [Linq.Enumerable]::SequenceEqual($keys,$prior.CandidateKeys)) {
                    $judgment.Distinctions = $prior.Distinctions
                    break
                }
            }
            if (!$judgment.Distinctions.Length) {
                $referents = [object[]]@($supported | ForEach-Object { $_.Referent })
                $judgment.Distinctions = [ProvidenceReverie]::CompareAlternatives($referents,'',2,$realized)
            }
        }
        $this.History.Add($judgment)
    }
}
class ProvidenceCapability {
    [string] $Key
    [type] $InputType
    [type] $OutputType
    [MemberInfo[]] $Path = @()
    [MethodInfo] $Method
    [MethodInfo] $ArgumentMethod
    # A supplier comes first. A realized type that the operation touches is also a dependency.
    [string[]] $Dependencies = @()
    [string] $Kind = 'ReflectedMember'
    [bool] $Valid = $true
    [bool] $Suspended
    [bool] $ObservedOnRealReferent = $false
    [long] $Applications = 0
    [long] $Successful = 0
    [long] $Failures = 0
    [long] $ElapsedTicks = 0
    [int] $Depth = 1
}
class ProvidenceWork {
    [object] $Referent
    [string] $CapabilityKey
    [ProvidenceWork] static Create([object]$target,[string]$key) {
        $w=[ProvidenceWork]::new();$w.Referent=$target;$w.CapabilityKey=$key;return $w
    }
}
class ProvidenceField {
    [int] $MaxDepth = 3
    [int] $MaxCapabilities = 6000
    [long] $MaxReferents = 250000
    [Dictionary[string,ProvidenceCapability]] $Capabilities = [Dictionary[string,ProvidenceCapability]]::new([StringComparer]::Ordinal)
    [HashSet[MethodInfo]] $ObservationMethods = [HashSet[MethodInfo]]::new()
    [Dictionary[object,HashSet[string]]] $ObservationBindings = [Dictionary[object,HashSet[string]]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    [Dictionary[string,ProvidenceReverie]] $Reveries = [Dictionary[string,ProvidenceReverie]]::new([StringComparer]::Ordinal)
    [Dictionary[object,List[ProvidenceReverie]]] $RequirementsByOwner = [Dictionary[object,List[ProvidenceReverie]]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    [Dictionary[string,ProvidencePercept]] $Percepts = [Dictionary[string,ProvidencePercept]]::new([StringComparer]::Ordinal)
    [Dictionary[string,List[ProvidencePercept]]] $RelationshipsByOwner = [Dictionary[string,List[ProvidencePercept]]]::new([StringComparer]::Ordinal)
    [Dictionary[string,List[ProvidencePercept]]] $RelationshipsByReferent = [Dictionary[string,List[ProvidencePercept]]]::new([StringComparer]::Ordinal)
    # The relationships an observation method concluded, by the key of their result.
    [Dictionary[string,List[ProvidencePercept]]] $Derivations = [Dictionary[string,List[ProvidencePercept]]]::new([StringComparer]::Ordinal)
    [Dictionary[string,string]] $FileObservations = [Dictionary[string,string]]::new([StringComparer]::Ordinal)
    [Dictionary[object,string]] $ReferentKeys = [Dictionary[object,string]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    [Dictionary[object,string]] $Families = [Dictionary[object,string]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    [Dictionary[string,object]] $ByKey = [Dictionary[string,object]]::new([StringComparer]::Ordinal)
    [Dictionary[string,List[ProvidencePercept]]] $PendingByKey = [Dictionary[string,List[ProvidencePercept]]]::new([StringComparer]::Ordinal)
    [Dictionary[string,List[string]]] $PendingWorkByKey = [Dictionary[string,List[string]]]::new([StringComparer]::Ordinal)
    [Dictionary[type,List[object]]] $ByType = [Dictionary[type,List[object]]]::new()
    # Compilers the caller trusts. An archive never grants this.
    [HashSet[string]] $Suppliers = [HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    [Dictionary[string,ProvidenceRealization]] $Realizations = [Dictionary[string,ProvidenceRealization]]::new([StringComparer]::Ordinal)
    [Dictionary[type,ProvidenceRealization]] $RealizedTypes = [Dictionary[type,ProvidenceRealization]]::new()
    [Queue[object]] $NewReferents = [Queue[object]]::new()
    [Queue[ProvidenceWork]] $Investigations = [Queue[ProvidenceWork]]::new()
    [HashSet[string]] $Scheduled = [HashSet[string]]::new([StringComparer]::Ordinal)
    [HashSet[string]] $ObservedPairs = [HashSet[string]]::new([StringComparer]::Ordinal)
    [HashSet[string]] $KnownCapabilities = [HashSet[string]]::new([StringComparer]::Ordinal)
    [long] $Observations = 0
    [long] $FilesCovered = 0
    [long] $BytesVerified = 0
    [long] $DistinctJoinPercepts = 0
    [long] $AcquiredCompositions = 0
    [long] $ActualCalls = 0
    [long] $Errors = 0
    [long] $RepeatedObservationsAvoided = 0
    [string] $State = 'Active'
    [bool] $PreferFocused = $false

    [string] ObjectKey([object]$o) {
        $key=''
        if ($this.ReferentKeys.TryGetValue($o,[ref]$key)) { return $key }
        throw 'Referent has not been registered'
    }
    [string] QualifiedKey([object]$o,[string]$suggested) {
        # Original source IDs and execution coordinates outrank incidental
        # traversal order. Borrowed CLR objects retain reference identity.
        switch ($o.GetType().Name) {
            'StudentSourceUnit' {
                if($o.Id){return 'source/'+[string]$o.Id}
            }
            'StudentSentenceEvidence' {
                if($o.Document -and $o.Document.Source){
                    return 'sentence/'+$o.Document.Source.Id+'/'+$o.Index
                }
            }
            'StudentTeacherObservation' {
                if($o.Document -and $o.Document.Source){
                    return 'teacher/'+$o.Document.Source.Id+'/'+$o.Start+'/'+$o.Length
                }
            }
            'StudentStockExecution' {
                if($o.Teacher -and $o.Teacher.Document){
                    return 'execution/'+$o.Teacher.Document.Source.Id+'/'+$o.Teacher.Start+'/'+
                        $o.Teacher.Length+'/'+$o.Recipe
                }
            }
            'StudentStockActivation' {
                if($o.Execution -and $o.Execution.Teacher -and $o.Execution.Teacher.Document){
                    return 'activation/'+$o.Execution.Teacher.Document.Source.Id+'/'+
                        $o.Execution.Teacher.Start+'/'+$o.Execution.Teacher.Length+'/'+
                        $o.Execution.Recipe+'/'+$o.Stage+'/'+$o.Axes+'/'+$o.Checksum
                }
            }
            'StudentStockNormalization' {
                if ($o.Execution -and $o.Execution.Teacher.Document.Source) {
                    return $this.QualifiedKey($o.Execution,$suggested)+'/normalization/'+$o.Site
                }
            }
            'StudentExecutionClockBearing' {
                if ($o.Execution -and $o.Execution.Teacher.Document.Source) {
                    return $this.QualifiedKey($o.Execution,$suggested)+'/token-clock'
                }
            }
            'StudentDecoderHandoff' {
                if ($o.Execution -and $o.Execution.Teacher.Document.Source) {
                    return $this.QualifiedKey($o.Execution,$suggested)+'/decoder-handoff'
                }
            }
            'StudentDecoderHandoffBearing' {
                if ($o.Handoff -and $o.Handoff.Execution.Teacher.Document.Source) {
                    return $this.QualifiedKey($o.Handoff,$suggested)+'/input-comparison'
                }
            }
            # One contest reads many outcomes. Name a step by its number: a name made from the step
            # before it would grow with every step.
            'StudentDurationTrial' {
                if ($o.Contest -and $this.ReferentKeys.ContainsKey($o.Contest)) { return $this.ReferentKeys[$o.Contest]+'/trial/'+$o.Rows.Length }
            }
            'StudentDurationInquiry' {
                if ($o.Source -and $this.ReferentKeys.ContainsKey($o.Source)) { return $this.ReferentKeys[$o.Source]+'/inquiry/'+$o.Contested.Length }
            }
            'StudentNormalizationClockBearing' {
                if ($o.Scope -and $o.Scope.Execution.Teacher.Document.Source) {
                    return $this.QualifiedKey($o.Scope,$suggested)+'/token-scope'
                }
            }
        }
        return $suggested
    }
    [bool] IsReferenceType([type]$t) {
        if ($null -eq $t -or $t.IsPrimitive -or $t.IsEnum -or $t.IsValueType -or $t -eq [string] -or $t -eq [object]) { return $false }
        if ($t -eq [byte[]] -or $t -eq [single[]] -or $t -eq [double[]] -or $t -eq [int[]] -or $t -eq [long[]]) { return $false }
        if ([Delegate].IsAssignableFrom($t) -or [IO.Stream].IsAssignableFrom($t)) { return $false }
        return $true
    }
    [type] ElementType([type]$t) {
        if ($t.IsArray) { return $t.GetElementType() }
        if ($t.IsGenericType) {
            foreach ($arg in $t.GetGenericArguments()) {
                if ($this.IsReferenceType($arg) -and $arg -ne [string]) { return $arg }
            }
        }
        return $t
    }
    [bool] ShouldInspect([type]$type) {
        if ($type.IsPrimitive -or $type.IsValueType -or $type -eq [string]) { return $false }
        # Limit automatic traversal to the Student's dynamically defined CLR types,
        # SMA ASTs, and actual source/semantic-bearing classes supplied by an adapter.
        if ($type.Assembly.IsDynamic) { return $true }
        $realization = $null
        if ($this.RealizedTypes.TryGetValue($type,[ref]$realization)) { return $this.Capabilities[$realization.Key()].Valid }
        if ([Management.Automation.Language.Ast].IsAssignableFrom($type)) { return $true }
        if ($type.FullName -and $type.FullName.StartsWith('System.Management.Automation.Language.',[StringComparison]::Ordinal)) { return $true }
        return $false
    }
    # A compiled declaration keeps its slots as fields, a PowerShell class as properties.
    static [MemberInfo[]] Slots([type] $type,[Dictionary[type,ProvidenceRealization]] $realized) {
        if ($realized.ContainsKey($type)) { return $type.GetFields([BindingFlags]'Public,Instance') }
        $slots = [List[MemberInfo]]::new()
        foreach ($property in $type.GetProperties([BindingFlags]'Public,Instance')) {
            if ($property.CanRead -and !$property.GetIndexParameters().Length) { $slots.Add($property) }
        }
        return $slots.ToArray()
    }
    static [type] SlotType([MemberInfo] $slot) {
        if ($slot -is [FieldInfo]) { return $slot.FieldType }
        return $slot.PropertyType
    }
    # Two revisions of one declaration share a CLR name, so a realized type is named by its identity.
    [string] TypeKey([type] $type) {
        $realization = $null
        if ($this.RealizedTypes.TryGetValue($type,[ref]$realization)) { return $realization.Key() }
        return $type.FullName
    }
    [string[]] RealizationsOf([type[]] $types) {
        $keys = [List[string]]::new()
        foreach ($type in $types) {
            $realization = $null
            if ($type -and $this.RealizedTypes.TryGetValue($type,[ref]$realization) -and !$keys.Contains($realization.Key())) { $keys.Add($realization.Key()) }
        }
        return $keys.ToArray()
    }

    # Admit one image. The caller names files and digests, never a CLR type: the field loads the
    # bytes it has checked. New-ProvidenceRealization establishes that the supplier made them.
    [void] Admit([ProvidenceRealization[]] $unit,[string] $imagePath) {
        $image = [IO.File]::ReadAllBytes($imagePath)
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($image))
        $fresh = [List[ProvidenceRealization]]::new()
        foreach ($entry in $unit) {
            $name = $entry.Name
            if (!$this.Suppliers.Contains($entry.Supplier)) { throw "The supplier of $name has no authority in this field: $($entry.Supplier)" }
            if ($digest -cne $entry.Artifact) { throw "The image of $name is not the one its supplier realized." }
            if ($entry.Semantic -eq [guid]::Empty -or $entry.Revision -eq [guid]::Empty) { throw "$name declares no definition and revision identity." }
            $known = $null
            if ($this.Realizations.TryGetValue($entry.Key(),[ref]$known)) {
                if ($known.Source -cne $entry.Source -or $known.Artifact -cne $entry.Artifact -or $known.Supplier -cne $entry.Supplier) {
                    throw "Conflicting evidence for one revision of $name."
                }
                if ($known.Type) { continue }
            } else {
                $others = @($this.Realizations.Values | Where-Object { $_.Semantic -eq $entry.Semantic })
                if ($others.Count -and !($others | Where-Object { $_.Revision -eq $entry.Predecessor -and $_.Name -ceq $name })) {
                    throw "This revision of $name does not succeed one the field holds."
                }
            }
            $fresh.Add($entry)
        }
        if (!$fresh.Count) { return }
        $assembly = [Reflection.Assembly]::Load($image)
        foreach ($entry in $fresh) {
            $type = $assembly.GetType($entry.Name,$true)
            if ($type.BaseType -ne [object] -or !$type.IsClass -or
                ![Linq.Enumerable]::SequenceEqual([string[]]$entry.Surface,[ProvidenceRealization]::Describe($type))) {
                throw "The image of $($entry.Name) does not have the surface its contract describes."
            }
            $entry.Type = $type
        }
        foreach ($entry in $fresh) {
            $this.Realizations[$entry.Key()] = $entry
            $this.RealizedTypes.Add($entry.Type,$entry)
            if (!$this.Capabilities.ContainsKey($entry.Key())) {
                $operation = [ProvidenceCapability]::new()
                $operation.Key=$entry.Key();$operation.Kind='Realization'
                $operation.InputType=$entry.Type;$operation.OutputType=$entry.Type
                $this.Capabilities.Add($operation.Key,$operation)
            }
        }
    }

    [bool] Register([object]$referent,[string]$key,[string]$family) {
        if ($null -eq $referent -or !$this.ShouldInspect($referent.GetType())) { return $false }
        if ($this.ReferentKeys.ContainsKey($referent)) {
            $this.RepeatedObservationsAvoided++
            return $false
        }
        $key=$this.QualifiedKey($referent,$key)
        if ($this.ReferentKeys.Count -ge $this.MaxReferents) { throw 'Configured canonical referent bound reached.' }
        if ($this.ByKey.ContainsKey($key) -and ![object]::ReferenceEquals($this.ByKey[$key],$referent)) {
            throw "Stable source key collision: $key"
        }
        $this.ReferentKeys.Add($referent,$key)
        $this.ByKey[$key]=$referent
        $claims=$null
        if($this.PendingByKey.TryGetValue($key,[ref]$claims)){
            foreach($claim in $claims){
                if($claim.OwnerKey -ceq $key){$claim.Owner=$referent}
                if($claim.ReferentKey -ceq $key){$claim.Referent=$referent}
                if($claim.Owner){$this.ReconsiderOwner($claim.Owner)}
            }
            $null=$this.PendingByKey.Remove($key)
        }
        $pendingJobs=$null
        if($this.PendingWorkByKey.TryGetValue($key,[ref]$pendingJobs)){
            foreach($capKey in $pendingJobs){$this.Schedule($referent,$capKey)}
            $null=$this.PendingWorkByKey.Remove($key)
        }
        $this.Families.Add($referent,$family)
        $type = $referent.GetType()
        if (!$this.ByType.ContainsKey($type)) { $this.ByType.Add($type,[List[object]]::new()) }
        $this.ByType[$type].Add($referent)
        $this.NewReferents.Enqueue($referent)
        foreach ($cap in $this.Capabilities.Values) {
            if ($cap.Valid -and $cap.InputType.IsAssignableFrom($type)) { $this.Schedule($referent,$cap.Key) }
        }
        return $true
    }
    [void] IndexRelationship([ProvidencePercept] $relationship) {
        $owner = $relationship.OwnerKey
        if (!$this.RelationshipsByOwner.ContainsKey($owner)) {
            $this.RelationshipsByOwner.Add($owner,[List[ProvidencePercept]]::new())
        }
        $this.RelationshipsByOwner[$owner].Add($relationship)
        $referent = $relationship.ReferentKey
        if (!$this.RelationshipsByReferent.ContainsKey($referent)) {
            $this.RelationshipsByReferent.Add($referent,[List[ProvidencePercept]]::new())
        }
        $this.RelationshipsByReferent[$referent].Add($relationship)
    }

    [ProvidencePercept[]] Alignments([object] $unit) {
        $key = $this.ObjectKey($unit)
        $links = [List[ProvidencePercept]]::new()
        $outgoing = $null
        if ($this.RelationshipsByOwner.TryGetValue($key,[ref]$outgoing)) {
            $links.AddRange($outgoing)
        }
        $incoming = $null
        if ($this.RelationshipsByReferent.TryGetValue($key,[ref]$incoming)) {
            foreach ($link in $incoming) {
                if ($link.OwnerKey -cne $key) { $links.Add($link) }
            }
        }
        return $links.ToArray()
    }

    # Referents found justified since the last withdrawal, readmission or release. A new
    # observation cannot undo a justification, so only those three clear the set.
    hidden [HashSet[object]] $Justified = [HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)

    # A conclusion drawn from another conclusion is justified only while that one is. An
    # object no observation method produced is a source and supports itself.
    [bool] Supported([object] $referent,[HashSet[object]] $visited) {
        if ($this.Justified.Contains($referent)) { return $true }
        if (!$this.Justify($referent,$visited)) { return $false }
        $null = $this.Justified.Add($referent)
        return $true
    }

    hidden [bool] Justify([object] $referent,[HashSet[object]] $visited) {
        if (!$visited.Add($referent)) { return $false }
        $realization = $null
        if ($this.RealizedTypes.TryGetValue($referent.GetType(),[ref]$realization) -and !$this.Capabilities[$realization.Key()].Valid) { return $false }
        $incoming = $null
        if (!$this.Derivations.TryGetValue($this.ObjectKey($referent),[ref]$incoming)) { return $true }
        foreach ($link in $incoming) {
            foreach ($bearing in $link.Bearings) {
                $operation = $null
                if (!$this.Capabilities.TryGetValue($bearing.CapabilityKey,[ref]$operation) -or $operation.Kind -cne 'ObservationMethod') { continue }
                if ($operation.Valid -and $bearing.Established -and $link.Owner -and $this.Supported($link.Owner,$visited)) { return $true }
            }
        }
        return $false
    }

    [void] IndexDerivation([ProvidencePercept] $relationship) {
        $key = $relationship.ReferentKey
        if (!$this.Derivations.ContainsKey($key)) { $this.Derivations.Add($key,[List[ProvidencePercept]]::new()) }
        if (!$this.Derivations[$key].Contains($relationship)) { $this.Derivations[$key].Add($relationship) }
    }

    [void] ReconsiderOwner([object] $owner) {
        $requirements = $null
        if (!$this.RequirementsByOwner.TryGetValue($owner,[ref]$requirements)) { return }
        $relationships = $null
        $null = $this.RelationshipsByOwner.TryGetValue($this.ObjectKey($owner),[ref]$relationships)
        $visited = [HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
        if (!$this.Supported($owner,$visited)) { $relationships = [List[ProvidencePercept]]::new() }
        foreach ($requirement in $requirements) { $requirement.Reconsider($relationships,$this.Capabilities,$this.RealizedTypes) }
    }

    [ProvidencePercept[]] ObservationsBy([object] $owner,[string] $operation) {
        $relationships = $null
        if (!$this.RelationshipsByOwner.TryGetValue($this.ObjectKey($owner),[ref]$relationships)) { return @() }
        $results = [List[ProvidencePercept]]::new()
        foreach ($relationship in $relationships) {
            if (!$relationship.Referent) { continue }
            foreach ($bearing in $relationship.Bearings) {
                if ($bearing.CapabilityKey -ceq $operation -and $bearing.Established) {
                    $results.Add($relationship)
                    break
                }
            }
        }
        return $results.ToArray()
    }

    [string] WorkToken([object]$referent,[string]$key) {
        return [string][Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($referent)+'/'+$this.ObjectKey($referent)+'/'+$key
    }

    # Compare two results of one observation method slot by slot. Borrowed evidence
    # must be the same object. Values the method allocates are compared by content.
    hidden [bool] SameOutcome([object] $left,[object] $right,[HashSet[object]] $visited) {
        if ([object]::ReferenceEquals($left,$right)) { return $true }
        if ($null -eq $left -or $null -eq $right -or $left.GetType() -ne $right.GetType()) { return $false }
        $type = $left.GetType()
        if ($type.IsValueType -or $type -eq [string]) { return [object]::Equals($left,$right) }
        if ($left -is [Array]) {
            if ($left.Length -ne $right.Length) { return $false }
            for ($i = 0; $i -lt $left.Length; $i++) {
                if (!$this.SameOutcome($left.GetValue($i),$right.GetValue($i),$visited)) { return $false }
            }
            return $true
        }
        if (!$type.Assembly.IsDynamic -and !$this.RealizedTypes.ContainsKey($type)) { return [object]::Equals($left,$right) }
        if (!$visited.Add($left)) { return $true }
        foreach ($property in [ProvidenceField]::Slots($type,$this.RealizedTypes)) {
            if (!$this.SameOutcome($property.GetValue($left),$property.GetValue($right),$visited)) { return $false }
        }
        return $true
    }

    # Release a recorded referent that the live evidence does not support. Its claims wait for the current result.
    # The parts that were named after it go with it. The current result has its own parts under those names.
    [void] Release([object] $referent) {
        $this.Justified.Clear()
        $prefix = $this.ObjectKey($referent)+'/PATH/'
        $parts = [List[object]]::new()
        foreach ($entry in $this.ByKey.GetEnumerator()) {
            if ($entry.Key.StartsWith($prefix,[StringComparison]::Ordinal) -and $entry.Key.IndexOf('/OBSERVE/',$prefix.Length,[StringComparison]::Ordinal) -lt 0) { $parts.Add($entry.Value) }
        }
        foreach ($part in $parts) { $this.ReleaseOne($part) }
        $this.ReleaseOne($referent)
    }
    hidden [void] ReleaseOne([object] $referent) {
        $key = $this.ObjectKey($referent)
        $null = $this.ReferentKeys.Remove($referent)
        $null = $this.ByKey.Remove($key)
        $null = $this.Families.Remove($referent)
        $null = $this.ByType[$referent.GetType()].Remove($referent)
        $null = $this.ObservationBindings.Remove($referent)
        $requirements = $null
        if ($this.RequirementsByOwner.Remove($referent,[ref]$requirements)) {
            foreach ($requirement in $requirements) { $requirement.Owner = $null; $requirement.Resolution = $null }
        }
        $claims = [List[ProvidencePercept]]::new()
        foreach ($claim in $this.Percepts.Values) {
            if ([object]::ReferenceEquals($claim.Owner,$referent)) { $claim.Owner = $null }
            elseif ([object]::ReferenceEquals($claim.Referent,$referent)) { $claim.Referent = $null }
            else { continue }
            $claims.Add($claim)
        }
        if ($claims.Count) { $this.PendingByKey[$key] = $claims }
    }

    # The basis is a digest of everything the recorded operations read: evidence, sources and
    # compiled images. When it is the one the archive holds, the operations would repeat what they
    # recorded, so their conclusions stand. The caller names one to repeat as a check.
    [int] Confirm([string] $basis,[string] $except) {
        $recorded = ''
        if (!$basis -or !$this.FileObservations.TryGetValue('basis',[ref]$recorded) -or $recorded -cne $basis) { return 0 }
        $confirmed = 0
        foreach ($relationship in $this.Percepts.Values) {
            if (!$relationship.Owner -or !$relationship.Referent -or $relationship.ReferentKey -ceq $except) { continue }
            foreach ($bearing in $relationship.Bearings) {
                if ($bearing.Established) { continue }
                $bearing.Owner = $relationship.Owner; $bearing.Referent = $relationship.Referent
                $bearing.Established = $true
                $confirmed++
            }
        }
        return $confirmed
    }

    [void] Schedule([object]$referent,[string]$key) {
        $cap=$null
        if (!$this.Capabilities.TryGetValue($key,[ref]$cap) -or !$cap.Valid -or $cap.Kind -ceq 'Realization') { return }
        if (!$cap.InputType.IsAssignableFrom($referent.GetType())) { return }
        if ($cap.Kind -ceq 'ObservationMethod') {
            $bindings = $null
            if (!$cap.Method -or !$this.ObservationBindings.TryGetValue($referent,[ref]$bindings) -or !$bindings.Contains($key)) { return }
            if ($this.ObservationsBy($referent,$key).Count) { return }
        }
        if ($cap.Method -or $cap.Kind -ceq 'ObservationMethod' -or $cap.Depth -gt 1) {
            $requirements=$null
            if (!$this.RequirementsByOwner.TryGetValue($referent,[ref]$requirements)) { return }
            $applicable=$false
            foreach($requirement in $requirements){
                if($requirement.NeededType -and $requirement.Accepts($key) -and
                    $requirement.NeededType.IsAssignableFrom($cap.OutputType)){
                    $applicable=$true
                    break
                }
            }
            if(!$applicable){return}
        }
        if ($this.Scheduled.Add($this.WorkToken($referent,$key))) { $this.Investigations.Enqueue([ProvidenceWork]::Create($referent,$key)) }
    }
    [void] IntroduceCapability([ProvidenceCapability]$cap) {
        if ($this.Capabilities.ContainsKey($cap.Key) -or $this.Capabilities.Count -ge $this.MaxCapabilities) { return }
        $this.Capabilities.Add($cap.Key,$cap)
        foreach ($knownType in $this.ByType.Keys) {
            if ($cap.InputType.IsAssignableFrom($knownType)) {
                foreach ($obj in $this.ByType[$knownType]) { $this.Schedule($obj,$cap.Key) }
            }
        }
        # An available typed capability can wake a previously blocked question.
        foreach ($reverie in $this.Reveries.Values) {
            if (!$reverie.Owner -or !$reverie.NeededType) { continue }
            if ($reverie.Accepts($cap.Key) -and $cap.InputType.IsAssignableFrom($reverie.Owner.GetType()) -and
                $reverie.NeededType.IsAssignableFrom($cap.OutputType)) {
                $this.Schedule($reverie.Owner,$cap.Key)
            }
        }
        # Compose typed property paths only after both constituents exist as actual
        # observed CLR operations. No named clock, morphology, or model target.
        if ($cap.Method -or $cap.Depth -ge $this.MaxDepth) { return }
        $existing=[ProvidenceCapability[]]@($this.Capabilities.Values)
        foreach ($other in $existing) {
            if ($other.Key -ceq $cap.Key) { continue }
            if ($this.Capabilities.Count -ge $this.MaxCapabilities) { break }
            if ($cap.Depth + $other.Depth -gt $this.MaxDepth) { continue }
            if ($other.InputType.IsAssignableFrom($cap.OutputType)) { $this.TryCompose($cap,$other) }
            if ($cap.InputType.IsAssignableFrom($other.OutputType)) { $this.TryCompose($other,$cap) }
        }
    }
    [string] OwnerTypeKey([type] $type) {
        if ($this.RealizedTypes.ContainsKey($type)) { return $this.TypeKey($type) }
        return $type.AssemblyQualifiedName
    }
    [void] TryCompose([ProvidenceCapability]$first,[ProvidenceCapability]$second) {
        if ($first.Kind -ceq 'ObservationMethod' -or $second.Kind -ceq 'ObservationMethod') { return }
        if ($first.Kind -ceq 'Realization' -or $second.Kind -ceq 'Realization') { return }
        if (!$first.ObservedOnRealReferent -or !$second.ObservedOnRealReferent -or !$first.Valid -or !$second.Valid) { return }
        if ($first.Depth + $second.Depth -gt $this.MaxDepth) { return }
        $path = [MemberInfo[]]@($first.Path + $second.Path)
        if ($path.Count -gt $this.MaxDepth) { return }
        $key = 'PATH/'+$this.OwnerTypeKey($first.InputType)+'/'+(($path | ForEach-Object { $this.TypeKey($_.DeclaringType) + '.' + $_.Name }) -join '->')
        if ($this.Capabilities.ContainsKey($key) -or $this.Capabilities.Count -ge $this.MaxCapabilities) { return }
        $composed=[ProvidenceCapability]::new()
        $composed.Key=$key;$composed.InputType=$first.InputType;$composed.OutputType=$second.OutputType
        $composed.Path=$path;$composed.Depth=$path.Count;$composed.Kind='AcquiredComposition'
        $composed.Dependencies=[string[]]@($first.Key,$second.Key)
        $this.AcquiredCompositions++
        $this.IntroduceCapability($composed)
    }

    # Uses names the admitted realizations the method runs. Withdrawing one withdraws what it concluded.
    [Dictionary[MethodInfo,string[]]] $ObservationUses = [Dictionary[MethodInfo,string[]]]::new()
    [void] PublishObservation([MethodInfo] $method) { $this.PublishObservation($method,@()) }
    [void] PublishObservation([MethodInfo] $method,[string[]] $uses) {
        if (!$method -or !$method.IsPublic -or $method.IsStatic -or $method.ContainsGenericParameters -or
            !$this.IsReferenceType($method.ReturnType) -or $method.GetParameters().Length -gt 1) {
            throw 'Expected a public, typed observation method with at most one argument.'
        }
        # A method of a compiled type is an operation its supplier made, and needs the same admission.
        foreach ($type in @($method.DeclaringType,$method.ReturnType)+@($method.GetParameters().ParameterType)) {
            if ($type -and !$this.RealizedTypes.ContainsKey($type) -and !$this.ShouldInspect($this.ElementType($type))) { throw "The field has not admitted $type." }
        }
        foreach ($needed in $uses) { if (!$this.Realizations.ContainsKey($needed)) { throw "The field has not admitted $needed." } }
        if (!$this.ObservationMethods.Add($method)) { return }
        $this.ObservationUses[$method] = $uses
        foreach ($requirement in $this.Reveries.Values) {
            if ($requirement.Owner -and $requirement.NeededType) { $this.FindObservation($requirement) }
        }
    }

    [void] FindObservation([ProvidenceReverie] $requirement) {
        $receiverType = $requirement.Owner.GetType()
        foreach ($method in $this.ObservationMethods) {
            if (!$method.DeclaringType.IsAssignableFrom($receiverType) -or
                !$requirement.NeededType.IsAssignableFrom($method.ReturnType) -or
                !$requirement.Accepts($this.ObservationName($method))) { continue }
            $parameters = $method.GetParameters()
            if (!$parameters.Length) {
                $this.BindObservation($requirement.Owner,$method,$null,$null)
                continue
            }
            # The argument is produced from an object reached directly from the
            # receiver. A clock on another execution is never an argument candidate.
            $routes = [List[ProvidenceCapability]]::new()
            foreach ($property in [ProvidenceField]::Slots($receiverType,$this.RealizedTypes)) {
                foreach ($factory in $this.ObservationMethods) {
                    if ($factory.GetParameters().Length -or !$factory.DeclaringType.IsAssignableFrom([ProvidenceField]::SlotType($property)) -or
                        !$parameters[0].ParameterType.IsAssignableFrom($factory.ReturnType) -or !$property.GetValue($requirement.Owner)) { continue }
                    $route = [ProvidenceCapability]::new()
                    $route.Path = @($property)
                    $route.ArgumentMethod = $factory
                    $routes.Add($route)
                }
            }
            if ($routes.Count -eq 1) {
                $this.BindObservation($requirement.Owner,$method,$routes[0].Path[0],$routes[0].ArgumentMethod)
            }
        }
    }

    [string] ObservationName([MethodInfo] $method) {
        return 'OBSERVE/'+$this.TypeKey($method.DeclaringType)+'/'+$method.Name+'/'+$this.TypeKey($method.ReturnType)
    }
    [string] ObservationKey([MethodInfo] $method,[MemberInfo] $route,[MethodInfo] $factory) {
        $key = $this.ObservationName($method)
        if ($route) { $key += '/'+$this.TypeKey($method.GetParameters()[0].ParameterType)+'/'+$route.Name+'/'+$this.TypeKey($factory.DeclaringType)+'/'+$factory.Name }
        return $key
    }

    [void] BindObservation([object] $owner,[MethodInfo] $method,[MemberInfo] $route,[MethodInfo] $factory) {
        $key = $this.ObservationKey($method,$route,$factory)
        $dependency = ''
        if ($route) {
            $argumentOwner = $route.GetValue($owner)
            if (!$argumentOwner) { return }
            $null = $this.Register($argumentOwner,$this.ObjectKey($owner)+'/argument-owner',$this.Families[$owner])
            $dependency = $this.ObservationKey($factory,$null,$null)
            $this.BindObservation($argumentOwner,$factory,$null,$null)
            if (!$this.Capabilities.ContainsKey($dependency)) { return }
        }
        $operation = $null
        if (!$this.Capabilities.TryGetValue($key,[ref]$operation)) {
            $operation = [ProvidenceCapability]::new()
            $operation.Key=$key
            $operation.InputType=$method.DeclaringType
            $operation.OutputType=$method.ReturnType
            $operation.Kind='ObservationMethod'
            $operation.Method=$method
            $operation.ArgumentMethod=$factory
            $types = [type[]]@(@($method.DeclaringType,$method.ReturnType)+@($method.GetParameters().ParameterType) | Where-Object { $_ })
            $operation.Dependencies = [string[]]@(@($this.RealizationsOf($types))+@($this.ObservationUses[$method]) | Where-Object { $_ } | Select-Object -Unique)
            if ($route) {
                $operation.Path=@($route)
                $operation.Dependencies=@($dependency)+$operation.Dependencies
            }
            foreach ($needed in $operation.Dependencies) { if (!$this.Capabilities[$needed].Valid) { $operation.Valid=$false } }
            $this.IntroduceCapability($operation)
            if (!$this.Capabilities.ContainsKey($key)) { return }
        } else {
            $operation.Method=$method
            $operation.ArgumentMethod=$factory
            if ($this.ObservationUses[$method] | Where-Object { $_ -cnotin $operation.Dependencies }) { throw "$key was recorded with other realizations." }
        }
        if (!$this.ObservationBindings.ContainsKey($owner)) {
            $this.ObservationBindings.Add($owner,[HashSet[string]]::new([StringComparer]::Ordinal))
        }
        $null = $this.ObservationBindings[$owner].Add($key)
        $this.Schedule($owner,$key)
    }
    [void] Inspect([object]$owner) {
        $type=$owner.GetType()
        foreach ($property in [ProvidenceField]::Slots($type,$this.RealizedTypes)) {
            $out=$this.ElementType([ProvidenceField]::SlotType($property))
            if ($out -eq [object]) {
                # PowerShell class adapters often declare object-valued borrowed references.
                # Read the actual value, preserving its runtime CLR type and identity.
                $observed=$property.GetValue($owner)
                if ($null -eq $observed) { continue }
                $out=$this.ElementType($observed.GetType())
            }
            if (!$this.IsReferenceType($out) -or !$this.ShouldInspect($out)) { continue }
            $key='PATH/'+$this.OwnerTypeKey($type)+'/'+$this.TypeKey($property.DeclaringType)+'.'+$property.Name
            if (!$this.Capabilities.ContainsKey($key)) {
                $c=[ProvidenceCapability]::new();$c.Key=$key;$c.InputType=$type;$c.OutputType=$out;$c.Path=[MemberInfo[]]@($property)
                $c.Dependencies=$this.RealizationsOf(@($type,$out))
                $this.IntroduceCapability($c)
            }
        }
    }
    [object[]] ReadTargets([object]$owner,[MemberInfo]$property) {
        $value=$property.GetValue($owner)
        if ($null -eq $value) { return @() }
        if ($value -is [System.Collections.IDictionary]) { return [object[]]@($value.Values) }
        if ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) {
            $items=[List[object]]::new()
            foreach ($element in $value) {
                if ($element -is [System.Collections.DictionaryEntry]) { $element=$element.Value }
                if ($null -ne $element) { $items.Add($element) }
            }
            return $items.ToArray()
        }
        return [object[]]@($value)
    }
    [void] Execute([ProvidenceWork]$work) {
        $cap=$null
        if (!$this.ReferentKeys.ContainsKey($work.Referent)) { return }
        if (!$this.Capabilities.TryGetValue($work.CapabilityKey,[ref]$cap) -or !$cap.Valid) {
            # Readmission must be able to schedule this work again.
            $null = $this.Scheduled.Remove($this.WorkToken($work.Referent,$work.CapabilityKey))
            return
        }
        if ($cap.Kind -ceq 'ObservationMethod' -and !$cap.Method) { return }
        if ($cap.Method -and $this.ObservationsBy($work.Referent,$cap.Key).Count) { return }
        $watch=[Diagnostics.Stopwatch]::StartNew()
        try {
            $nodes=[object[]]@($work.Referent)
            if ($cap.Method) {
                $arguments = [object[]]@()
                if ($cap.ArgumentMethod) {
                    $argumentOwner = $cap.Path[0].GetValue($work.Referent)
                    if (!$argumentOwner) { return }
                    $null = $this.Register($argumentOwner,$this.ObjectKey($work.Referent)+'/argument-owner',$this.Families[$work.Referent])
                    $supplier = $cap.Dependencies[0]
                    $supplied = $this.ObservationsBy($argumentOwner,$supplier)
                    if (!$supplied.Count) {
                        $this.Execute([ProvidenceWork]::Create($argumentOwner,$supplier))
                        $supplied = $this.ObservationsBy($argumentOwner,$supplier)
                    }
                    $parameter = $cap.Method.GetParameters()[0]
                    if ($supplied.Count -ne 1 -or !$parameter.ParameterType.IsInstanceOfType($supplied[0].Referent)) { return }
                    $arguments = [object[]]@($supplied[0].Referent)
                }
                $result = $cap.Method.Invoke($work.Referent,$arguments)
                $nodes = if ($result) { @($result) } else { @() }
            }
            foreach ($property in $(if (!$cap.Method) { $cap.Path })) {
                $next=[List[object]]::new()
                $seen=[HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
                foreach ($node in $nodes) {
                    if ($null -eq $node -or !$property.DeclaringType.IsAssignableFrom($node.GetType())) { continue }
                    foreach ($item in $this.ReadTargets($node,$property)) {
                        if ($seen.Add($item) -and $this.ShouldInspect($item.GetType())) { $next.Add($item) }
                    }
                }
                $nodes=$next.ToArray()
                if (!$nodes.Count) { break }
            }
            $cap.Applications++
            $this.ActualCalls++
            if ($nodes.Count -eq 0) {
                # Null properties are often legitimate. Absence without an actual
                # investigative requirement is not an independently acquired reverie.
                return
            }
            $cap.Successful++
            if (!$cap.ObservedOnRealReferent) {
                $cap.ObservedOnRealReferent=$true
                $existing=[ProvidenceCapability[]]@($this.Capabilities.Values)
                foreach ($other in $existing) {
                    if ($other.ObservedOnRealReferent -and $other.Valid -and $other.Key -cne $cap.Key) {
                        if ($other.InputType.IsAssignableFrom($cap.OutputType)) { $this.TryCompose($cap,$other) }
                        if ($cap.InputType.IsAssignableFrom($other.OutputType)) { $this.TryCompose($other,$cap) }
                    }
                }
            }
            $ownerKey=$this.ObjectKey($work.Referent)
            $family=$this.Families[$work.Referent]
            $index=0
            foreach ($result in $nodes) {
                $id=$ownerKey+'/'+$cap.Key+'['+$index+']'
                if ($cap.Method) {
                    $resultKey = $this.QualifiedKey($result,$id)
                    $known = $null
                    if ($this.ByKey.TryGetValue($resultKey,[ref]$known)) {
                        $visited = [HashSet[object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
                        if ($this.SameOutcome($known,$result,$visited)) { $result = $known }
                        else {
                            $this.Release($known)
                            $requirements = $null
                            if ($this.RequirementsByOwner.TryGetValue($work.Referent,[ref]$requirements)) {
                                foreach ($requirement in $requirements) {
                                    if ($requirement.Accepts($cap.Key) -and $requirement.NeededType.IsInstanceOfType($result)) { $requirement.Supersede($resultKey,$cap.Key) }
                                }
                            }
                        }
                    }
                }
                $null=$this.Register($result,$id,$family)
                $targetKey=$this.ObjectKey($result)
                $relationKey=$ownerKey+' => '+$targetKey
                $edgeKey=$relationKey+'/'+$cap.Key
                if ($this.ObservedPairs.Add($edgeKey)) {
                    $p=$null
                    if (!$this.Percepts.TryGetValue($relationKey,[ref]$p)) {
                        $p=[ProvidencePercept]::new();$p.Key=$relationKey;$p.Owner=$work.Referent;$p.Referent=$result
                        $p.OwnerKey=$ownerKey;$p.ReferentKey=$targetKey
                        $this.Percepts.Add($relationKey,$p)
                        $this.IndexRelationship($p)
                    }
                    $prior=$null
                    foreach($candidate in $p.Bearings){
                        if($candidate.CapabilityKey -ceq $cap.Key -and $candidate.SourceFamily -ceq $family){
                            $prior=$candidate;break
                        }
                    }
                    if($prior){
                        # A persisted bearing is verified again against the real CLR graph.
                        $prior.Owner=$work.Referent;$prior.Referent=$result
                        $prior.Valid=$cap.Valid
                        $prior.Established=$true
                        $this.RepeatedObservationsAvoided++
                    } else {
                        $bearing=[ProvidenceBearing]::new();$bearing.Owner=$work.Referent;$bearing.Referent=$result
                        $bearing.OwnerKey=$ownerKey;$bearing.ReferentKey=$targetKey;$bearing.CapabilityKey=$cap.Key
                        $bearing.SourceFamily=$family;$bearing.ObservedAt=[DateTime]::UtcNow
                        $p.Bearings.Add($bearing)
                        if ($cap.Method) { $this.IndexDerivation($p) }
                        if ($p.Bearings.Count -eq 2) { $this.DistinctJoinPercepts++ }
                        $this.Observations++
                    }
                    $p.Reconsider($this.Capabilities)
                }
                if ($cap.Method) { $this.ReconsiderOwner($result) }
                $index++
            }
            $this.ReconsiderOwner($work.Referent)
        } catch {
            $cap.Failures++;$this.Errors++
            # Missing evidence leaves the question open. Let readmission try it again.
            $null=$this.Scheduled.Remove($this.WorkToken($work.Referent,$cap.Key))
            $id=$this.ObjectKey($work.Referent)+'/'+$cap.Key
            if (!$this.Reveries.ContainsKey($id)) {
                $gap=[ProvidenceReverie]::new();$gap.Key=$id;$gap.OwnerKey=$this.ObjectKey($work.Referent)
                $gap.MissingCapability=$cap.Key;$gap.Reason=$_.Exception.GetType().FullName+': '+$_.Exception.Message
                $this.Reveries.Add($id,$gap)
            }
        } finally { $cap.ElapsedTicks += $watch.ElapsedTicks }
    }
    [bool] Step() {
        $focus=$this.PreferFocused
        $this.PreferFocused=!$this.PreferFocused
        if ($focus -and $this.Investigations.Count -gt 0) {
            $this.Execute($this.Investigations.Dequeue());return $true
        }
        if ($this.NewReferents.Count -gt 0) { $this.Inspect($this.NewReferents.Dequeue());return $true }
        if ($this.Investigations.Count -gt 0) { $this.Execute($this.Investigations.Dequeue());return $true }
        return $false
    }
    [int] Advance([int]$budget) {
        $done=0
        for($n=0;$n -lt $budget;$n++) { if (!$this.Step()) { break };$done++ }
        $this.State=if($done -eq 0){'Quiescent'}else{'Active'}
        return $done
    }
    [void] Withdraw([string]$key) {
        if (!$this.Capabilities.ContainsKey($key)) { throw 'Unknown acquired capability' }
        $this.Capabilities[$key].Suspended = $true
        $this.Justified.Clear()
        $pending=[Queue[string]]::new();$pending.Enqueue($key)
        $visited=[HashSet[string]]::new([StringComparer]::Ordinal)
        while($pending.Count){
            $item=$pending.Dequeue()
            if(!$visited.Add($item)){continue}
            $this.Capabilities[$item].Valid=$false
            foreach($child in $this.Capabilities.Values){ if($item -cin $child.Dependencies){$pending.Enqueue($child.Key)} }
        }
        foreach($p in $this.Percepts.Values){$p.Reconsider($this.Capabilities)}
        foreach ($owner in $this.RequirementsByOwner.Keys) { $this.ReconsiderOwner($owner) }
    }
    [void] Restore([string]$key) {
        if (!$this.Capabilities.ContainsKey($key)) { throw 'Unknown acquired capability' }
        $this.Capabilities[$key].Suspended=$false
        $this.Justified.Clear()
        $changed=$true
        while($changed){
            $changed=$false
            foreach($cap in $this.Capabilities.Values){
                if($cap.Valid -or $cap.Suspended){continue}
                $all=$true;foreach($dependency in $cap.Dependencies){if(!$this.Capabilities[$dependency].Valid){$all=$false;break}}
                if($all){$cap.Valid=$true;$changed=$true}
            }
        }
        foreach($p in $this.Percepts.Values){$p.Reconsider($this.Capabilities)}
        foreach ($owner in $this.RequirementsByOwner.Keys) { $this.ReconsiderOwner($owner) }
        foreach($type in $this.ByType.Keys){
            foreach($obj in $this.ByType[$type]){
                foreach($cap in $this.Capabilities.Values){if($cap.Valid -and $cap.InputType.IsAssignableFrom($type)){$this.Schedule($obj,$cap.Key)}}
            }
        }
    }
    [ProvidenceReverie] Require([object]$owner,[type]$neededType,[string]$reason) { return $this.Require($owner,$neededType,$reason,$null) }
    # Ask what one published observation shows about the owner.
    [ProvidenceReverie] Require([object]$owner,[MethodInfo]$method,[string]$reason) { return $this.Require($owner,$method.ReturnType,$reason,$method) }
    hidden [ProvidenceReverie] Require([object]$owner,[type]$neededType,[string]$reason,[MethodInfo]$method) {
        if(!$this.ReferentKeys.ContainsKey($owner)){throw 'Requirement owner must be an observed canonical referent.'}
        if(!$this.IsReferenceType($neededType)){throw 'Requirement must identify a CLR referent type.'}
        $id=$this.ObjectKey($owner)+'/needs/'+$this.TypeKey($neededType)+'/'+$reason
        $r=$null
        if(!$this.Reveries.TryGetValue($id,[ref]$r)){
            $r=[ProvidenceReverie]::new();$r.Key=$id;$r.OwnerKey=$this.ObjectKey($owner)
            $r.NeededType=$neededType;$r.Reason=$reason
            $this.Reveries.Add($id,$r)
        }
        if([object]::ReferenceEquals($r.Owner,$owner)){return $r}
        $r.Owner=$owner
        $r.Observation=if($method){$this.ObservationName($method)}else{''}
        if(!$this.RequirementsByOwner.ContainsKey($owner)){
            $this.RequirementsByOwner.Add($owner,[List[ProvidenceReverie]]::new())
        }
        $this.RequirementsByOwner[$owner].Add($r)
        $this.ReconsiderOwner($owner)
        $this.FindObservation($r)
        foreach($c in $this.Capabilities.Values){
            if($c.Valid -and $r.Accepts($c.Key) -and $c.InputType.IsAssignableFrom($owner.GetType()) -and
                $neededType.IsAssignableFrom($c.OutputType)){$this.Schedule($owner,$c.Key)}
        }
        return $r
    }
    [object] Status() {
        $withdrawn=0;foreach($p in $this.Percepts.Values){if($p.Reliance -ceq 'Withdrawn'){$withdrawn++}}
        $acquired=0;foreach($p in $this.Percepts.Values){if($p.Acquired){$acquired++}}
        return [pscustomobject]@{ State=$this.State; Referents=$this.ReferentKeys.Count; StructuralRelations=$this.Percepts.Count
            AcquiredPercepts=$acquired
            MultiplePathRelations=$this.DistinctJoinPercepts; Capabilities=$this.Capabilities.Count; AcquiredCompositions=$this.AcquiredCompositions
            Reveries=$this.Reveries.Count; Withdrawn=$withdrawn; Observations=$this.Observations; Calls=$this.ActualCalls
            PendingRoots=$this.NewReferents.Count; PendingInvestigations=$this.Investigations.Count; FilesCovered=$this.FilesCovered
            BytesVerified=$this.BytesVerified; RepeatedObservationsAvoided=$this.RepeatedObservationsAvoided; Errors=$this.Errors }
    }
}

function New-ProvidenceField { [CmdletBinding()]param() return [ProvidenceField]::new() }


# Resolve a source-defined PowerShell class by semantic CLR full name when its
# generated assembly name changes across processes. Never deserialize as text.
function Resolve-ProvidenceType {
    param([Parameter(Mandatory)][string]$Identity,[ProvidenceField]$Field)
    if($Identity.StartsWith('REALIZE/',[StringComparison]::Ordinal)){
        if(!$Field.Realizations.ContainsKey($Identity)){throw "The archive names a realization it does not hold: $Identity"}
        return $Field.Realizations[$Identity].Type
    }
    $type=[type]::GetType($Identity,$false)
    if($type){return $type}
    $fullName=$Identity.Split(',')[0].Trim()
    foreach($assembly in [AppDomain]::CurrentDomain.GetAssemblies()){
        $candidate=$assembly.GetType($fullName,$false)
        if($candidate){return $candidate}
    }
    throw "CLR type unavailable in this process: $fullName; import its actual source module first"
}

function Save-ProvidenceField {
    [CmdletBinding()]param([Parameter(Mandatory)][ProvidenceField]$Field,[Parameter(Mandatory)][string]$Path)
    $full=[IO.Path]::GetFullPath($Path)
    $directory=[IO.Path]::GetDirectoryName($full);$null=[IO.Directory]::CreateDirectory($directory)
    $tmp=$full+'.'+[guid]::NewGuid().ToString('N')+'.partial'
    $writer=[IO.BinaryWriter]::new([IO.File]::Open($tmp,[IO.FileMode]::CreateNew))
    try {
        $writer.Write('Providence-StructuralField/6')
        $writer.Write($Field.Realizations.Count)
        foreach($entry in $Field.Realizations.Values){
            $writer.Write($entry.Name)
            foreach($id in $entry.Semantic,$entry.Revision,$entry.Predecessor){$writer.Write($id.ToByteArray())}
            $writer.Write($entry.Supplier);$writer.Write($entry.Source);$writer.Write($entry.Artifact)
            $writer.Write($entry.Surface.Length)
            foreach($line in $entry.Surface){$writer.Write($line)}
        }
        $writer.Write($Field.FileObservations.Count)
        foreach($entry in $Field.FileObservations.GetEnumerator()){$writer.Write($entry.Key);$writer.Write($entry.Value)}
        $writer.Write($Field.Capabilities.Count)
        foreach($cap in $Field.Capabilities.Values){
            $writer.Write($cap.Key)
            $writer.Write($Field.TypeKey($cap.InputType))
            $writer.Write($Field.TypeKey($cap.OutputType))
            $writer.Write($cap.Path.Length)
            foreach($member in $cap.Path){$writer.Write($Field.TypeKey($member.DeclaringType));$writer.Write($member.Name)}
            $writer.Write($cap.Valid);$writer.Write($cap.ObservedOnRealReferent);$writer.Write($cap.Suspended)
            $writer.Write($cap.Kind)
            $writer.Write($cap.Applications);$writer.Write($cap.Successful);$writer.Write($cap.Failures);$writer.Write($cap.ElapsedTicks)
            $writer.Write($cap.Dependencies.Length)
            foreach($depend in $cap.Dependencies){$writer.Write($depend)}
        }
        $writer.Write($Field.Percepts.Count)
        foreach($p in $Field.Percepts.Values){
            $writer.Write($p.OwnerKey);$writer.Write($p.ReferentKey);$writer.Write($p.Reliance)
            $writer.Write($p.Acquired);$writer.Write($p.Version);$writer.Write($p.Scope)
            $writer.Write($p.Bearings.Count)
            foreach($b in $p.Bearings){
                $writer.Write($b.CapabilityKey);$writer.Write($b.SourceFamily);$writer.Write($b.Valid)
                $writer.Write($b.ObservedAt.ToBinary())
            }
        }
        $writer.Write($Field.Reveries.Count)
        foreach($r in $Field.Reveries.Values){
            $writer.Write($r.Key);$writer.Write($r.OwnerKey);$writer.Write([string]$r.MissingCapability)
            $writer.Write($r.Reason);$writer.Write($r.Status);$writer.Write($r.Version)
            $writer.Write([string]$r.ResolutionCapability)
            $writer.Write($(if($r.NeededType){$Field.TypeKey($r.NeededType)}else{''}))
            $writer.Write($r.History.Count)
            foreach ($judgment in $r.History) {
                $writer.Write($judgment.Version);$writer.Write($judgment.ObservedAt.ToBinary())
                $writer.Write($judgment.Status);$writer.Write($judgment.ResolutionCapability)
                $writer.Write($judgment.CandidateKeys.Length)
                foreach ($key in $judgment.CandidateKeys) { $writer.Write($key) }
                $writer.Write($judgment.Distinctions.Length)
                foreach ($distinction in $judgment.Distinctions) {
                    $writer.Write($distinction.DeclaringType);$writer.Write($distinction.MemberName)
                    $writer.Write($distinction.DistinctValues);$writer.Write($distinction.ReferenceIdentity)
                    foreach ($slot in $distinction.Partition) { $writer.Write($slot) }
                }
            }
        }
        $pending=[List[object[]]]::new()
        foreach($job in $Field.Investigations){
            if($Field.ReferentKeys.ContainsKey($job.Referent)){
                $pending.Add([object[]]@($Field.ObjectKey($job.Referent),$job.CapabilityKey))
            }
        }
        foreach($kv in $Field.PendingWorkByKey.GetEnumerator()){
            foreach($capKey in $kv.Value){$pending.Add([object[]]@($kv.Key,$capKey))}
        }
        $writer.Write($pending.Count)
        foreach($entry in $pending){$writer.Write([string]$entry[0]);$writer.Write([string]$entry[1])}
        $writer.Flush();$writer.BaseStream.Flush($true)
    } finally {$writer.Dispose()}
    [IO.File]::Move($tmp,$full,$true)
}

function Import-ProvidenceField {
    # Supplier names the compilers the caller trusts and Realized the directory of their images,
    # each named by its digest. Both are needed only when the archive holds compiled declarations.
    [CmdletBinding()]param([Parameter(Mandatory)][string]$Path,[switch]$CapabilitiesOnly,[string[]]$Supplier,[string]$Realized)
    $field=[ProvidenceField]::new()
    foreach($digest in $Supplier){$null=$field.Suppliers.Add($digest)}
    $reader=[IO.BinaryReader]::new([IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).Path))
    try {
        $schema = $reader.ReadString()
        if($schema -cnotin 'Providence-StructuralField/2','Providence-StructuralField/3','Providence-StructuralField/4','Providence-StructuralField/5','Providence-StructuralField/6'){
            throw 'Unsupported field version; do not silently flatten or discard prior evidence'
        }
        if($schema -ceq 'Providence-StructuralField/6'){
            $number=$reader.ReadInt32()
            $units=@(for($i=0;$i -lt $number;$i++){
                $entry=[ProvidenceRealization]::new();$entry.Name=$reader.ReadString()
                $entry.Semantic=[guid]::new($reader.ReadBytes(16));$entry.Revision=[guid]::new($reader.ReadBytes(16));$entry.Predecessor=[guid]::new($reader.ReadBytes(16))
                $entry.Supplier=$reader.ReadString();$entry.Source=$reader.ReadString();$entry.Artifact=$reader.ReadString()
                $length=$reader.ReadInt32();$entry.Surface=[string[]]@(for($j=0;$j -lt $length;$j++){$reader.ReadString()})
                $entry
            })
            if($units.Count -and !$Realized){throw 'The archive holds compiled declarations; name the directory of their images.'}
            # In recorded order, so that a successor follows its predecessor.
            foreach($image in [string[]]@($units.Artifact | Select-Object -Unique)){
                $field.Admit(@($units | Where-Object Artifact -CEQ $image),[IO.Path]::Join($Realized,$image+'.dll'))
            }
        }
        $files=$reader.ReadInt32()
        for($i=0;$i -lt $files;$i++){$key=$reader.ReadString();$field.FileObservations[$key]=$reader.ReadString()}
        $count=$reader.ReadInt32()
        for($i=0;$i -lt $count;$i++){
            $c=[ProvidenceCapability]::new();$c.Key=$reader.ReadString()
            $c.InputType=Resolve-ProvidenceType $reader.ReadString() $field
            $c.OutputType=Resolve-ProvidenceType $reader.ReadString() $field
            $n=$reader.ReadInt32();$members=[List[MemberInfo]]::new()
            for($j=0;$j -lt $n;$j++){
                $decl=Resolve-ProvidenceType $reader.ReadString() $field;$memberName=$reader.ReadString()
                $member=[ProvidenceField]::Slots($decl,$field.RealizedTypes) | Where-Object Name -CEQ $memberName | Select-Object -First 1
                if(!$member){throw "Missing method contract $($decl.FullName).$memberName"}
                $members.Add($member)
            }
            $c.Path=$members.ToArray();$c.Depth=$c.Path.Count
            $c.Valid=$reader.ReadBoolean();$c.ObservedOnRealReferent=$reader.ReadBoolean()
            if ($schema -cne 'Providence-StructuralField/2') { $c.Suspended=$reader.ReadBoolean() }
            else { $c.Suspended = !$c.Valid }
            if ($schema -cin 'Providence-StructuralField/4','Providence-StructuralField/5','Providence-StructuralField/6') { $c.Kind=$reader.ReadString() }
            $c.Applications=$reader.ReadInt64();$c.Successful=$reader.ReadInt64()
            $c.Failures=$reader.ReadInt64();$c.ElapsedTicks=$reader.ReadInt64()
            $deps=$reader.ReadInt32();$c.Dependencies=[string[]]@(for($j=0;$j -lt $deps;$j++){$reader.ReadString()})
            # Admission above introduced each realization. Its recorded validity stands.
            $field.Capabilities[$c.Key]=$c
            if($c.Depth -gt 1){$c.Kind='AcquiredComposition';$field.AcquiredCompositions++}
        }
        if($CapabilitiesOnly){
            # Keep the original archive intact. Rebind and reobserve live CLR evidence.
            foreach($cap in $field.Capabilities.Values){$cap.ObservedOnRealReferent=$false}
            return $field
        }
        $claims=$reader.ReadInt32()
        for($i=0;$i -lt $claims;$i++){
            $p=[ProvidencePercept]::new()
            $p.OwnerKey=$reader.ReadString();$p.ReferentKey=$reader.ReadString()
            $p.Key=$p.OwnerKey+' => '+$p.ReferentKey
            $p.Reliance=$reader.ReadString();$p.Acquired=$reader.ReadBoolean()
            $p.Version=$reader.ReadInt64();$p.Scope=$reader.ReadString()
            $evidence=$reader.ReadInt32()
            for($j=0;$j -lt $evidence;$j++){
                $b=[ProvidenceBearing]::new();$b.OwnerKey=$p.OwnerKey;$b.ReferentKey=$p.ReferentKey
                $b.CapabilityKey=$reader.ReadString();$b.SourceFamily=$reader.ReadString();$b.Valid=$reader.ReadBoolean()
                if ($schema -cne 'Providence-StructuralField/2') { $b.ObservedAt=[datetime]::FromBinary($reader.ReadInt64()) }
                # The archive holds what was concluded. An observation method has to support it again.
                $b.Established = $field.Capabilities[$b.CapabilityKey].Kind -cne 'ObservationMethod'
                $p.Bearings.Add($b)
                if (!$b.Established) { $field.IndexDerivation($p) }
            }
            $field.Percepts[$p.Key]=$p
            $field.IndexRelationship($p)
            foreach($key in @($p.OwnerKey,$p.ReferentKey)){
                if(!$field.PendingByKey.ContainsKey($key)){$field.PendingByKey[$key]=[List[ProvidencePercept]]::new()}
                $field.PendingByKey[$key].Add($p)
            }
        }
        $gaps=$reader.ReadInt32()
        for($i=0;$i -lt $gaps;$i++){
            $r=[ProvidenceReverie]::new()
            $r.Key=$reader.ReadString();$r.OwnerKey=$reader.ReadString();$r.MissingCapability=$reader.ReadString()
            $r.Reason=$reader.ReadString();$r.Status=$reader.ReadString();$r.Version=$reader.ReadInt64()
            $r.ResolutionCapability=$reader.ReadString()
            $typeName=$reader.ReadString()
            if($typeName){$r.NeededType=Resolve-ProvidenceType $typeName $field}
            if ($schema -cne 'Providence-StructuralField/2') {
                $count = $reader.ReadInt32()
                for ($j=0;$j -lt $count;$j++) {
                    $judgment = [ProvidenceReverieJudgment]::new()
                    $judgment.Version=$reader.ReadInt64()
                    $judgment.ObservedAt=[datetime]::FromBinary($reader.ReadInt64())
                    $judgment.Status=$reader.ReadString()
                    $judgment.ResolutionCapability=$reader.ReadString()
                    $length=$reader.ReadInt32()
                    $judgment.CandidateKeys=[string[]]@(for ($k=0;$k -lt $length;$k++) { $reader.ReadString() })
                    if ($schema -cin 'Providence-StructuralField/5','Providence-StructuralField/6') {
                        $numberOfDistinctions = $reader.ReadInt32()
                        $judgment.Distinctions = [ProvidenceDistinction[]]@(for ($k=0;$k -lt $numberOfDistinctions;$k++) {
                            $distinction = [ProvidenceDistinction]::new()
                            $distinction.DeclaringType = $reader.ReadString()
                            $distinction.MemberName = $reader.ReadString()
                            $distinction.DistinctValues = $reader.ReadInt32()
                            $distinction.ReferenceIdentity = $reader.ReadBoolean()
                            $distinction.Partition = [int[]]@(for ($slot=0;$slot -lt $length;$slot++) { $reader.ReadInt32() })
                            $distinction
                        })
                    }
                    $r.History.Add($judgment)
                }
            }
            # The journal keeps the archived judgment. Nothing is live to support it yet.
            if ($r.Status -cin 'Resolved','Ambiguous') { $r.Status = 'Unbound' }
            $field.Reveries[$r.Key]=$r
        }
        $jobs=$reader.ReadInt32()
        for($i=0;$i -lt $jobs;$i++){
            $key=$reader.ReadString();$capKey=$reader.ReadString()
            if(!$field.PendingWorkByKey.ContainsKey($key)){$field.PendingWorkByKey[$key]=[List[string]]::new()}
            $field.PendingWorkByKey[$key].Add($capKey)
        }
        # Canonical CLR objects are never reconstructed from display names. Actual
        # source scans must rebind them; pending work resumes when their owners appear.
        return $field
    } finally {$reader.Dispose()}
}

Export-ModuleMember -Function New-ProvidenceField,Save-ProvidenceField,Import-ProvidenceField
