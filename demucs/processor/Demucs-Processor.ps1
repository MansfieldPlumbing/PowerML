<#
.SYNOPSIS
Demucs v4 with six stems on a processor, in PowerShell alone: 7.8 seconds of stereo in, six stereo stems out. Split-Song.ps1 loads it.
.DESCRIPTION
Open-DemucsProcessor lays the author's weights out in the order the arithmetic uses them, once, and keeps the result as demucs-6s.tables
(111 MB) in the downloads folder. Invoke-DemucsProcessor runs one piece of a song. No runtime, no library, nothing to install.

How it stays quick: the few loops that do the arithmetic are written in PowerShell below, with a type on every variable. The first part of
this file turns those loops into machine instructions through .NET, four, eight or sixteen numbers at a time. Everything else is ordinary
PowerShell. Test-Processor.ps1 checks every kind of layer against the textbook formula.

The model is Hybrid Transformer Demucs by Simon Rouard, Francisco Massa and Alexandre Défossez (https://arxiv.org/abs/2211.08553). Layer
sizes and order come from their source: https://github.com/adefossez/demucs, commit 829d218, MIT licence. The weights are theirs and are not
under the licence of this script, and neither is demucs-6s.tables, which is made of them.
.PARAMETER Threads
How many processor threads to use. By default, all of them.
.PARAMETER CheckBounds
Checks every read and write of the fast loops. Slower. For work on this file.
.EXAMPLE
. ./Demucs-Processor.ps1; $m = Open-DemucsProcessor 5c90dfd2.safetensors .; $stems = Invoke-DemucsProcessor $mix
#>
#requires -Version 7.5
param([int]$Threads = [Environment]::ProcessorCount, [switch]$CheckBounds)
$ErrorActionPreference = 'Stop'

# ==============================================================================================================================
# 1. Turning typed PowerShell loops into machine instructions
# ==============================================================================================================================
# A loop is an ordinary PowerShell script block: typed parameters, typed variables, for, while, if, and arithmetic. PowerShell has already
# parsed it, so this walks the parsed tree and writes the matching .NET instructions, which .NET compiles for the processor it runs on.
#
# [Wide] stands for the widest group of numbers the processor handles at once: 16, 8 or 4. Its methods are those of .NET's
# Vector512, Vector256 or Vector128, plus Load and Store. Two things differ from plain PowerShell: single stays single in arithmetic, and
# a number too big for its type wraps round.

class LoopCompiler {
    static [type] $Kit; static [type] $Wide; static [type] $WideInt; static [int] $Count; static [bool] $Check
    static [Collections.Generic.Dictionary[string, Reflection.Emit.DynamicMethod]] $Made = [Collections.Generic.Dictionary[string, Reflection.Emit.DynamicMethod]]::new()
    static [Collections.Generic.Dictionary[string, Reflection.Emit.DynamicMethod]] $Shared = [Collections.Generic.Dictionary[string, Reflection.Emit.DynamicMethod]]::new()

    static [Collections.Generic.Dictionary[string, type[]]] $Takes = [Collections.Generic.Dictionary[string, type[]]]::new()

    [Reflection.Emit.ILGenerator] $IL
    [string] $Title
    [bool] $Looking
    static [Reflection.Emit.ILGenerator] $Aside
    [Collections.Generic.Dictionary[string, Reflection.Emit.LocalBuilder]] $Locals = [Collections.Generic.Dictionary[string, Reflection.Emit.LocalBuilder]]::new([StringComparer]::OrdinalIgnoreCase)
    [Collections.Generic.Dictionary[string, Reflection.Emit.LocalBuilder]] $Starts = [Collections.Generic.Dictionary[string, Reflection.Emit.LocalBuilder]]::new([StringComparer]::OrdinalIgnoreCase)

    static LoopCompiler() {
        $space = 'System.Runtime.Intrinsics'
        $bits = if ([Runtime.Intrinsics.Vector512]::IsHardwareAccelerated) { 512 } elseif ([Runtime.Intrinsics.Vector256]::IsHardwareAccelerated) { 256 } else { 128 }
        [LoopCompiler]::Kit = [object].Assembly.GetType("$space.Vector$bits")
        $open = [object].Assembly.GetType("$space.Vector$bits``1")
        [LoopCompiler]::Wide = $open.MakeGenericType([float]); [LoopCompiler]::WideInt = $open.MakeGenericType([int]); [LoopCompiler]::Count = $bits / 32
        [LoopCompiler]::Aside = [Reflection.Emit.DynamicMethod]::new('Aside', [void], [type[]]@(), [LoopCompiler].Module, $true).GetILGenerator()
    }

    # Compiles a loop and, for one whose last two parameters are $from and $to, a small starter that many threads can share.
    static [void] Add([string]$name, [scriptblock]$body) {
        $params = $body.Ast.ParamBlock.Parameters
        $types = [type[]]@($params | ForEach-Object { $_.StaticType })
        $method = [Reflection.Emit.DynamicMethod]::new($name, [void], $types, [LoopCompiler].Module, $true)
        $c = [LoopCompiler]::new(); $c.IL = $method.GetILGenerator(); $c.Title = $name
        for ($i = 0; $i -lt $types.Length; $i++) {
            $key = $params[$i].Name.VariablePath.UserPath
            $local = $c.IL.DeclareLocal($types[$i]); $c.Locals[$key] = $local
            $c.IL.Emit([Reflection.Emit.OpCodes]::Ldarg, [int16]$i); $c.IL.Emit([Reflection.Emit.OpCodes]::Stloc, $local)
            if ($types[$i].IsArray) { $c.KeepStart($key) }
        }
        $c.Block($body.Ast.EndBlock.Statements)
        $c.IL.Emit([Reflection.Emit.OpCodes]::Ret)
        [LoopCompiler]::Made[$name] = $method
        if ($types.Length -lt 2 -or $params[-1].Name.VariablePath.UserPath -ne 'to') { return }

        # starter(state, part): state holds the arguments, then the grain and the count
        $start = [Reflection.Emit.DynamicMethod]::new("$name.Part", [void], [type[]]@([object[]], [int]), [LoopCompiler].Module, $true)
        $g = $start.GetILGenerator(); $op = [Reflection.Emit.OpCodes]; $n = $types.Length - 2
        $fetch = { param($k, $t) $g.Emit($op::Ldarg_0); $g.Emit($op::Ldc_I4, [int]$k); $g.Emit($op::Ldelem_Ref); $g.Emit($op::Unbox_Any, $t) }
        for ($i = 0; $i -lt $n; $i++) { & $fetch $i $types[$i] }
        $g.Emit($op::Ldarg_1); & $fetch $n ([int]); $g.Emit($op::Mul)
        $g.Emit($op::Ldarg_1); $g.Emit($op::Ldc_I4_1); $g.Emit($op::Add); & $fetch $n ([int]); $g.Emit($op::Mul); & $fetch ($n + 1) ([int])
        $g.Emit($op::Call, [Math].GetMethod('Min', [type[]]@([int], [int])))
        $g.Emit($op::Call, $method); $g.Emit($op::Ret)
        [LoopCompiler]::Shared[$name] = $start; [LoopCompiler]::Takes[$name] = $types
    }

    [exception] Refuse([Management.Automation.Language.Ast]$at, [string]$why) { return [InvalidOperationException]::new("Loop $($this.Title), line $($at.Extent.StartLineNumber): $why in '$($at.Extent.Text)'") }

    # Remembers where an array's first number lies, so that reading it needs no more than an address.
    [void] KeepStart([string]$key) {
        $array = $this.Locals[$key]; $kind = $array.LocalType.GetElementType()
        if (-not $this.Starts.ContainsKey($key)) { $this.Starts[$key] = $this.IL.DeclareLocal($kind.MakeByRefType()) }
        $find = [Runtime.InteropServices.MemoryMarshal].GetMethods() | Where-Object { $_.Name -eq 'GetArrayDataReference' -and $_.IsGenericMethod } | Select-Object -First 1
        $this.IL.Emit([Reflection.Emit.OpCodes]::Ldloc, $array); $this.IL.Emit([Reflection.Emit.OpCodes]::Call, $find.MakeGenericMethod($kind)); $this.IL.Emit([Reflection.Emit.OpCodes]::Stloc, $this.Starts[$key])
    }

    # ---- statements ----
    [void] Block($statements) { foreach ($s in $statements) { $this.Statement($s) } }

    [void] Statement([Management.Automation.Language.Ast]$s) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]
        if ($s -is [Management.Automation.Language.AssignmentStatementAst]) { $this.Assign($s) }
        elseif ($s -is [Management.Automation.Language.ForStatementAst]) {
            if ($s.Initializer) { $this.Statement($s.Initializer) }
            $this.Loop($s.Condition, $s.Body, $s.Iterator)
        }
        elseif ($s -is [Management.Automation.Language.WhileStatementAst]) { $this.Loop($s.Condition, $s.Body, $null) }
        elseif ($s -is [Management.Automation.Language.IfStatementAst]) {
            $end = $g.DefineLabel()
            foreach ($clause in $s.Clauses) {
                $next = $g.DefineLabel(); $null = $this.Expression($clause.Item1); $g.Emit($op::Brfalse, $next)
                $this.Block($clause.Item2.Statements); $g.Emit($op::Br, $end); $g.MarkLabel($next)
            }
            if ($s.ElseClause) { $this.Block($s.ElseClause.Statements) }
            $g.MarkLabel($end)
        }
        elseif ($s -is [Management.Automation.Language.PipelineAst] -and $s.PipelineElements.Count -eq 1) {
            $e = $s.PipelineElements[0]
            if ($e -is [Management.Automation.Language.CommandAst]) { $this.CallLoop($e) }
            elseif ($e.Expression -is [Management.Automation.Language.UnaryExpressionAst] -and "$($e.Expression.TokenKind)" -match 'PlusPlus|MinusMinus') {
                $local = $this.Locals[$e.Expression.Child.VariablePath.UserPath]
                $g.Emit($op::Ldloc, $local); $g.Emit($op::Ldc_I4_1); if ($local.LocalType -eq [long]) { $g.Emit($op::Conv_I8) }
                $g.Emit($(if ("$($e.Expression.TokenKind)" -match 'Plus') { $op::Add } else { $op::Sub })); $g.Emit($op::Stloc, $local)
            }
            elseif ($this.Expression($e.Expression) -ne [void]) { throw $this.Refuse($s, 'a value that goes nowhere') }
        }
        else { throw $this.Refuse($s, $s.GetType().Name) }
    }

    [void] Loop($condition, $body, $iterator) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]; $top = $g.DefineLabel(); $test = $g.DefineLabel()
        $g.Emit($op::Br, $test); $g.MarkLabel($top)
        $this.Block($body.Statements); if ($iterator) { $this.Statement($iterator) }
        $g.MarkLabel($test); $null = $this.Expression($condition); $g.Emit($op::Brtrue, $top)
    }

    [void] CallLoop([Management.Automation.Language.CommandAst]$e) {
        $callee = [LoopCompiler]::Made[$e.GetCommandName()]
        if (-not $callee) { throw $this.Refuse($e, 'an unknown loop') }
        $wanted = $callee.GetParameters()
        if ($wanted.Length -ne $e.CommandElements.Count - 1) { throw $this.Refuse($e, 'a wrong number of arguments') }
        for ($i = 0; $i -lt $wanted.Length; $i++) { $this.As($e.CommandElements[$i + 1], $wanted[$i].ParameterType) }
        $this.IL.Emit([Reflection.Emit.OpCodes]::Call, $callee)
    }

    [void] Assign([Management.Automation.Language.AssignmentStatementAst]$s) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]; $left = $s.Left; $type = $null; $how = "$($s.Operator)"
        $value = $s.Right.Expression ?? $s.Right.PipelineElements[0].Expression
        if ($left -is [Management.Automation.Language.ConvertExpressionAst]) { $type = $this.TypeOf($left.Type); $left = $left.Child }
        if ($left -is [Management.Automation.Language.IndexExpressionAst]) {
            $kind = $this.Address($left, 1)
            if ($how -ne 'Equals') { $g.Emit($op::Dup); $g.Emit($op::Ldobj, $kind) }
            $this.As($value, $kind); $this.Combine($how, $s); $g.Emit($op::Stobj, $kind); return
        }
        $key = $left.VariablePath.UserPath
        if (-not $this.Locals.ContainsKey($key)) {
            if (-not $type) { throw $this.Refuse($s, 'a new variable without a type') }
            $this.Locals[$key] = $g.DeclareLocal($type)
        }
        $local = $this.Locals[$key]
        if ($type -and $type -ne $local.LocalType) { throw $this.Refuse($s, 'a second type for one variable') }
        if ($how -ne 'Equals') { $g.Emit($op::Ldloc, $local) }
        $this.As($value, $local.LocalType)
        if ($local.LocalType -eq [LoopCompiler]::Wide -and $how -ne 'Equals') { $null = $this.CallKit($how.Replace('PlusEquals', 'Add').Replace('MinusEquals', 'Subtract').Replace('MultiplyEquals', 'Multiply'), @($local.LocalType, $local.LocalType), $s) }
        else { $this.Combine($how, $s) }
        $g.Emit($op::Stloc, $local)
        if ($local.LocalType.IsArray) { $this.KeepStart($key) }
    }
    [void] Combine([string]$how, $s) {
        $op = [Reflection.Emit.OpCodes]
        switch ($how) { 'Equals' { return } 'PlusEquals' { $this.IL.Emit($op::Add) } 'MinusEquals' { $this.IL.Emit($op::Sub) } 'MultiplyEquals' { $this.IL.Emit($op::Mul) } default { throw $this.Refuse($s, $how) } }
    }

    # ---- expressions: each leaves its value on the stack and tells its type ----
    [type] TypeOf($t) {
        switch ($t.TypeName.FullName) { 'Wide' { return [LoopCompiler]::Wide } 'WideInt' { return [LoopCompiler]::WideInt } }
        return $t.TypeName.GetReflectionType()
    }

    [int] Rank([type]$t) { return [Array]::IndexOf([type[]]@([int], [long], [float], [double]), $t) }
    [void] Convert([type]$from, [type]$to, $at) {
        if ($from -eq $to -or $to.IsAssignableFrom($from)) { return }
        $op = [Reflection.Emit.OpCodes]
        if ($this.Rank($from) -lt 0 -or $this.Rank($to) -lt 0) { throw $this.Refuse($at, "$($from.Name) where $($to.Name) belongs") }
        if ($this.Rank($from) -ge 2 -and $this.Rank($to) -lt 2) {      # PowerShell rounds
            $this.IL.Emit($op::Conv_R8); $this.IL.Emit($op::Call, [Math].GetMethod('Round', [type[]]@([double])))
        }
        $this.IL.Emit($(if ($to -eq [int]) { $op::Conv_I4 } elseif ($to -eq [long]) { $op::Conv_I8 } elseif ($to -eq [float]) { $op::Conv_R4 } else { $op::Conv_R8 }))
    }

    # a plain number takes the type it is used as
    [void] As($e, [type]$type) {
        $sign = 1; $plain = $e
        while ($plain -is [Management.Automation.Language.ParenExpressionAst] -and $plain.Pipeline.PipelineElements.Count -eq 1) { $plain = $plain.Pipeline.PipelineElements[0].Expression }
        if ($plain -is [Management.Automation.Language.UnaryExpressionAst] -and "$($plain.TokenKind)" -eq 'Minus') { $sign = -1; $plain = $plain.Child }
        if ($plain -is [Management.Automation.Language.ConstantExpressionAst] -and $plain.Value -isnot [string] -and $this.Rank($type) -ge 0) {
            $op = [Reflection.Emit.OpCodes]; $v = $sign * $plain.Value
            if ($type -eq [int]) { $this.IL.Emit($op::Ldc_I4, [int]$v) } elseif ($type -eq [long]) { $this.IL.Emit($op::Ldc_I8, [long]$v) }
            elseif ($type -eq [float]) { $this.IL.Emit($op::Ldc_R4, [float]$v) } else { $this.IL.Emit($op::Ldc_R8, [double]$v) }
            return
        }
        $this.Convert($this.Expression($e), $type, $e)
    }

    [bool] IsPlain($e) { return $e -is [Management.Automation.Language.ConstantExpressionAst] -and $e.Value -isnot [string] }

    # What type an expression will have. It is written to a method that is never run.
    [type] Look($e) {
        $real = $this.IL; $was = $this.Looking; $this.IL = [LoopCompiler]::Aside; $this.Looking = $true
        try { return $this.Expression($e) } finally { $this.IL = $real; $this.Looking = $was }
    }
    [void] Fetch($local) { if (-not $this.Looking) { $this.IL.Emit([Reflection.Emit.OpCodes]::Ldloc, $local) } }

    [type] Expression($e) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]
        if ($e -is [Management.Automation.Language.PipelineAst] -and $e.PipelineElements.Count -eq 1) { $e = $e.PipelineElements[0] }
        if ($e -is [Management.Automation.Language.CommandExpressionAst]) { $e = $e.Expression }
        if ($e -is [Management.Automation.Language.ParenExpressionAst]) { return $this.Expression($e.Pipeline) }
        if ($e -is [Management.Automation.Language.VariableExpressionAst]) {
            $local = $null; if (-not $this.Locals.TryGetValue($e.VariablePath.UserPath, [ref]$local)) { throw $this.Refuse($e, 'an unknown variable') }
            $this.Fetch($local); return $local.LocalType
        }
        if ($this.IsPlain($e)) { $type = $e.Value.GetType(); $this.As($e, $type); return $type }
        if ($e -is [Management.Automation.Language.ConvertExpressionAst]) { $type = $this.TypeOf($e.Type); $this.As($e.Child, $type); return $type }
        if ($e -is [Management.Automation.Language.IndexExpressionAst]) { $type = $this.Address($e, 1); $g.Emit($op::Ldobj, $type); return $type }
        if ($e -is [Management.Automation.Language.UnaryExpressionAst] -and "$($e.TokenKind)" -eq 'Minus') { $type = $this.Expression($e.Child); $g.Emit($op::Neg); return $type }
        if ($e -is [Management.Automation.Language.BinaryExpressionAst]) { return $this.Binary($e) }
        if ($e -is [Management.Automation.Language.InvokeMemberExpressionAst]) { return $this.Invoke($e) }
        if ($e -is [Management.Automation.Language.MemberExpressionAst]) {
            if ($e.Static -and $e.Expression.TypeName.FullName -eq 'Wide' -and $e.Member.Value -eq 'Count') { $g.Emit($op::Ldc_I4, [LoopCompiler]::Count); return [int] }
            if ($e.Member.Value -eq 'Length') { $null = $this.Expression($e.Expression); $g.Emit($op::Ldlen); $g.Emit($op::Conv_I4); return [int] }
        }
        throw $this.Refuse($e, $e.GetType().Name)
    }

    [type] Binary($e) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]; $how = "$($e.Operator)"
        $a = $this.Look($e.Left); $b = $this.Look($e.Right)
        if ($a -eq [LoopCompiler]::Wide -or $b -eq [LoopCompiler]::Wide) {
            $null = $this.Expression($e.Left); $null = $this.Expression($e.Right)
            return $this.CallKit(@{ Plus = 'Add'; Minus = 'Subtract'; Multiply = 'Multiply'; Divide = 'Divide' }[$how], @($a, $b), $e)
        }
        if ($how -in 'And', 'Or') { $null = $this.Expression($e.Left); $null = $this.Expression($e.Right); $g.Emit($(if ($how -eq 'And') { $op::And } else { $op::Or })); return [bool] }
        $type = if ($how -in 'Shl', 'Shr') { $a } elseif ($this.IsPlain($e.Left) -and $this.Rank($a) -le 3 -and $this.Rank($b) -ge 2) { $b } elseif ($this.IsPlain($e.Right) -and $this.Rank($a) -ge 2) { $a }
        else { @([int], [long], [float], [double])[[Math]::Max($this.Rank($a), $this.Rank($b))] }
        if ($how -eq 'Divide' -and $this.Rank($type) -lt 2) { $type = [double] }
        $this.As($e.Left, $type); $this.As($e.Right, $(if ($how -in 'Shl', 'Shr') { [int] } else { $type }))
        switch ($how) {
            'Plus' { $g.Emit($op::Add); return $type } 'Minus' { $g.Emit($op::Sub); return $type } 'Multiply' { $g.Emit($op::Mul); return $type }
            'Divide' { $g.Emit($op::Div); return $type } 'Rem' { $g.Emit($op::Rem); return $type } 'Shl' { $g.Emit($op::Shl); return $type } 'Shr' { $g.Emit($op::Shr); return $type }
            'Ilt' { $g.Emit($op::Clt); return [bool] } 'Igt' { $g.Emit($op::Cgt); return [bool] } 'Ieq' { $g.Emit($op::Ceq); return [bool] }
            'Ile' { $g.Emit($op::Cgt); $g.Emit($op::Ldc_I4_0); $g.Emit($op::Ceq); return [bool] } 'Ige' { $g.Emit($op::Clt); $g.Emit($op::Ldc_I4_0); $g.Emit($op::Ceq); return [bool] }
            'Ine' { $g.Emit($op::Ceq); $g.Emit($op::Ldc_I4_0); $g.Emit($op::Ceq); return [bool] }
        }
        throw $this.Refuse($e, $how)
    }

    # The address of array[index]. When checking, it first makes sure that the next $many numbers are inside.
    [type] Address($e, [int]$many) { return $this.AddressOf($e.Target, $e.Index, $many) }
    [type] AddressOf($array, $index, [int]$many) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]; $start = $null
        if ($array -isnot [Management.Automation.Language.VariableExpressionAst] -or -not $this.Starts.TryGetValue($array.VariablePath.UserPath, [ref]$start)) { throw $this.Refuse($array, 'something that is not an array') }
        $kind = $start.LocalType.GetElementType(); $size = [Runtime.InteropServices.Marshal]::SizeOf([type]$kind)
        $this.Fetch($start); $this.As($index, [long])
        if ([LoopCompiler]::Check -and -not $this.Looking) {
            $at = $g.DeclareLocal([long]); $bad = $g.DefineLabel(); $good = $g.DefineLabel(); $g.Emit($op::Stloc, $at)
            $g.Emit($op::Ldloc, $at); $g.Emit($op::Ldc_I4_0); $g.Emit($op::Conv_I8); $g.Emit($op::Blt, $bad)
            $g.Emit($op::Ldloc, $at); $g.Emit($op::Ldc_I4, $many); $g.Emit($op::Conv_I8); $g.Emit($op::Add)
            $this.Fetch($this.Locals[$array.VariablePath.UserPath]); $g.Emit($op::Ldlen); $g.Emit($op::Conv_I8); $g.Emit($op::Ble, $good); $g.MarkLabel($bad)
            $g.Emit($op::Ldstr, "Loop $($this.Title), line $($array.Extent.StartLineNumber): $($array.Extent.Text)[$($index.Extent.Text)] is outside the array"); $g.Emit($op::Newobj, [IndexOutOfRangeException].GetConstructor([type[]]@([string]))); $g.Emit($op::Throw)
            $g.MarkLabel($good); $g.Emit($op::Ldloc, $at)
        }
        $g.Emit($op::Conv_I); $g.Emit($op::Ldc_I4, $size); $g.Emit($op::Conv_I); $g.Emit($op::Mul); $g.Emit($op::Add)
        return $kind
    }

    [type] Invoke($e) {
        $g = $this.IL; $op = [Reflection.Emit.OpCodes]; $what = $e.Member.Value; $in = @($e.Arguments)
        $owner = $e.Expression.TypeName
        if ($what -eq 'new' -and $owner -is [Management.Automation.Language.ArrayTypeName]) {
            $kind = $owner.GetReflectionType().GetElementType(); $this.As($in[0], [int]); $g.Emit($op::Newarr, $kind); return $kind.MakeArrayType()
        }
        if ($owner.FullName -eq 'Wide') {
            $w = [LoopCompiler]::Wide
            if ($what -eq 'Load') { $null = $this.AddressOf($in[0], $in[1], [LoopCompiler]::Count); $g.Emit($op::Unaligned, [byte]4); $g.Emit($op::Ldobj, $w); return $w }
            if ($what -eq 'Store') { $null = $this.AddressOf($in[1], $in[2], [LoopCompiler]::Count); $null = $this.Expression($in[0]); $g.Emit($op::Unaligned, [byte]4); $g.Emit($op::Stobj, $w); return [void] }
            if ($what -eq 'Create') { $this.As($in[0], [float]); return $this.CallKit('Create', @([float]), $e) }
            if ($what -eq 'ShiftLeft') { $null = $this.Expression($in[0]); $this.As($in[1], [int]); return $this.CallKit($what, @([LoopCompiler]::WideInt, [int]), $e) }
            return $this.CallKit($what, @(foreach ($a in $in) { $this.Expression($a) }), $e)
        }
        $type = $this.TypeOf($e.Expression); $kinds = [type[]]@(foreach ($a in $in) { $this.Look($a) })
        # when one argument is a plain number, it follows the others
        for ($i = 0; $i -lt $in.Count; $i++) { if ($this.IsPlain($in[$i]) -and $in.Count -gt 1) { $kinds[$i] = $kinds[1 - $i] } }
        $method = $type.GetMethod($what, $kinds); if (-not $method) { throw $this.Refuse($e, 'an unknown method') }
        for ($i = 0; $i -lt $in.Count; $i++) { $this.As($in[$i], $method.GetParameters()[$i].ParameterType) }
        $g.Emit($op::Call, $method); return $method.ReturnType
    }

    # a method of Vector512, Vector256 or Vector128 that takes these types
    [type] CallKit([string]$what, [type[]]$types, $at) {
        foreach ($m in [LoopCompiler]::Kit.GetMethods()) {
            if ($m.Name -ne $what -or $m.GetParameters().Length -ne $types.Length) { continue }
            foreach ($t in [float], [int]) {
                if ($m.IsGenericMethodDefinition) { if ($m.GetGenericArguments().Length -ne 1) { continue }; $try = $m.MakeGenericMethod($t) } else { $try = $m }
                $fits = $true; $p = $try.GetParameters()
                for ($i = 0; $i -lt $types.Length; $i++) { if ($p[$i].ParameterType -ne $types[$i]) { $fits = $false; break } }
                if ($fits) { $this.IL.Emit([Reflection.Emit.OpCodes]::Call, $try); return $try.ReturnType }
            }
        }
        throw $this.Refuse($at, "no method $what for these types")
    }
}
[LoopCompiler]::Check = $CheckBounds
$wide = [LoopCompiler]::Count
$workers = [Threading.Tasks.ParallelOptions]::new(); $workers.MaxDegreeOfParallelism = $Threads

# Runs a loop over $count pieces of work, spread over the threads.
function Invoke-Loop([string]$name, [int]$count, [object[]]$with) {
    $grain = [int][Math]::Ceiling($count / ($Threads * 6))
    $state = [object[]]::new($with.Length + 2); $state[-2] = $grain; $state[-1] = $count
    $wanted = [LoopCompiler]::Takes[$name]; if ($wanted.Length -ne $state.Length) { throw "$name takes $($wanted.Length - 2) arguments, not $($with.Length)" }
    for ($i = 0; $i -lt $with.Length; $i++) { $state[$i] = [Management.Automation.LanguagePrimitives]::ConvertTo($with[$i], $wanted[$i]) }
    $start = [LoopCompiler]::Shared[$name].CreateDelegate([Action[int]], $state)
    $null = [Threading.Tasks.Parallel]::For(0, [int][Math]::Ceiling($count / $grain), $workers, $start)
}

# ==============================================================================================================================
# 2. The loops
# ==============================================================================================================================

# The one that does nearly all the work. For each of $count places it adds up inputs times weights:
#     y[place, out] = bias[out] + the sum, over taps and inputs, of x[place + tap, in] * w[tap, in, out]
# A convolution, a transposed convolution, a linear layer and both halves of attention are all this sum with different taps.
# It takes six places and two groups of outputs at a time, because that keeps the processor's arithmetic units full.
[LoopCompiler]::Add('Mix-Tile', {
    param([float[]]$x, [long]$xAt, [long]$xStep, [int[]]$taps, [int]$ins, [float[]]$w, [float[]]$bias, [float[]]$y, [long]$yAt, [long]$yStep, [int]$count, [int]$groups)
    [int]$lot = [Wide]::Count; [int]$many = $taps.Length
    [int]$tapsNow = [Math]::Max(1, [int][Math]::Floor(384 / $ins)); [int]$insNow = 384
    [long]$s1 = $xStep; [long]$s2 = 2 * $xStep; [long]$s3 = 3 * $xStep; [long]$s4 = 4 * $xStep; [long]$s5 = 5 * $xStep
    [long]$z1 = $yStep; [long]$z2 = 2 * $yStep; [long]$z3 = 3 * $yStep; [long]$z4 = 4 * $yStep; [long]$z5 = 5 * $yStep
    [Wide]$a0 = [Wide]::Create(0); [Wide]$a1 = $a0; [Wide]$b0 = $a0; [Wide]$b1 = $a0; [Wide]$c0 = $a0; [Wide]$c1 = $a0
    [Wide]$d0 = $a0; [Wide]$d1 = $a0; [Wide]$e0 = $a0; [Wide]$e1 = $a0; [Wide]$f0 = $a0; [Wide]$f1 = $a0; [Wide]$w0 = $a0; [Wide]$w1 = $a0; [Wide]$v = $a0
    # a slice of the inputs at a time, so that the weights in use stay in the nearest cache
    for ([int]$t0 = 0; $t0 -lt $many; $t0 += $tapsNow) {
        [int]$t1 = [Math]::Min($many, $t0 + $tapsNow)
        for ([int]$n0 = 0; $n0 -lt $ins; $n0 += $insNow) {
            [int]$n1 = [Math]::Min($ins, $n0 + $insNow)
            [int]$g = 0
            while ($g + 2 -le $groups) {
                [long]$k0 = [long]$g * $lot * $many * $ins + ([long]$t0 * $ins + $n0) * 2 * $lot
                [long]$out = $yAt + $g * $lot; [long]$in = $xAt + $n0; [int]$i = 0; [int]$t = 0; [long]$k = 0; [long]$at = 0; [long]$end = 0
                while ($i + 6 -le $count) {
                    if ($t0 + $n0 -gt 0) {
                        $a0 = [Wide]::Load($y, $out); $a1 = [Wide]::Load($y, $out + $lot); $b0 = [Wide]::Load($y, $out + $z1); $b1 = [Wide]::Load($y, $out + $z1 + $lot)
                        $c0 = [Wide]::Load($y, $out + $z2); $c1 = [Wide]::Load($y, $out + $z2 + $lot); $d0 = [Wide]::Load($y, $out + $z3); $d1 = [Wide]::Load($y, $out + $z3 + $lot)
                        $e0 = [Wide]::Load($y, $out + $z4); $e1 = [Wide]::Load($y, $out + $z4 + $lot); $f0 = [Wide]::Load($y, $out + $z5); $f1 = [Wide]::Load($y, $out + $z5 + $lot)
                    } else {
                        if ($bias.Length -gt 0) { $a0 = [Wide]::Load($bias, $g * $lot); $a1 = [Wide]::Load($bias, $g * $lot + $lot) } else { $a0 = [Wide]::Create(0); $a1 = $a0 }
                        $b0 = $a0; $b1 = $a1; $c0 = $a0; $c1 = $a1; $d0 = $a0; $d1 = $a1; $e0 = $a0; $e1 = $a1; $f0 = $a0; $f1 = $a1
                    }
                    $k = $k0
                    for ($t = $t0; $t -lt $t1; $t++) {
                        $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                        while ($at -lt $end) {
                            $w0 = [Wide]::Load($w, $k); $w1 = [Wide]::Load($w, $k + $lot)
                            $v = [Wide]::Create($x[$at]); $a0 = [Wide]::FusedMultiplyAdd($v, $w0, $a0); $a1 = [Wide]::FusedMultiplyAdd($v, $w1, $a1)
                            $v = [Wide]::Create($x[$at + $s1]); $b0 = [Wide]::FusedMultiplyAdd($v, $w0, $b0); $b1 = [Wide]::FusedMultiplyAdd($v, $w1, $b1)
                            $v = [Wide]::Create($x[$at + $s2]); $c0 = [Wide]::FusedMultiplyAdd($v, $w0, $c0); $c1 = [Wide]::FusedMultiplyAdd($v, $w1, $c1)
                            $v = [Wide]::Create($x[$at + $s3]); $d0 = [Wide]::FusedMultiplyAdd($v, $w0, $d0); $d1 = [Wide]::FusedMultiplyAdd($v, $w1, $d1)
                            $v = [Wide]::Create($x[$at + $s4]); $e0 = [Wide]::FusedMultiplyAdd($v, $w0, $e0); $e1 = [Wide]::FusedMultiplyAdd($v, $w1, $e1)
                            $v = [Wide]::Create($x[$at + $s5]); $f0 = [Wide]::FusedMultiplyAdd($v, $w0, $f0); $f1 = [Wide]::FusedMultiplyAdd($v, $w1, $f1)
                            $k += 2 * $lot; $at++
                        }
                    }
                    [Wide]::Store($a0, $y, $out); [Wide]::Store($a1, $y, $out + $lot); [Wide]::Store($b0, $y, $out + $z1); [Wide]::Store($b1, $y, $out + $z1 + $lot)
                    [Wide]::Store($c0, $y, $out + $z2); [Wide]::Store($c1, $y, $out + $z2 + $lot); [Wide]::Store($d0, $y, $out + $z3); [Wide]::Store($d1, $y, $out + $z3 + $lot)
                    [Wide]::Store($e0, $y, $out + $z4); [Wide]::Store($e1, $y, $out + $z4 + $lot); [Wide]::Store($f0, $y, $out + $z5); [Wide]::Store($f1, $y, $out + $z5 + $lot)
                    $i += 6; $in += 6 * $xStep; $out += 6 * $yStep
                }
                while ($i -lt $count) {      # the places left over, one at a time
                    if ($t0 + $n0 -gt 0) { $a0 = [Wide]::Load($y, $out); $a1 = [Wide]::Load($y, $out + $lot) }
                    elseif ($bias.Length -gt 0) { $a0 = [Wide]::Load($bias, $g * $lot); $a1 = [Wide]::Load($bias, $g * $lot + $lot) } else { $a0 = [Wide]::Create(0); $a1 = $a0 }
                    $k = $k0
                    for ($t = $t0; $t -lt $t1; $t++) {
                        $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                        while ($at -lt $end) {
                            $v = [Wide]::Create($x[$at]); $a0 = [Wide]::FusedMultiplyAdd($v, [Wide]::Load($w, $k), $a0); $a1 = [Wide]::FusedMultiplyAdd($v, [Wide]::Load($w, $k + $lot), $a1)
                            $k += 2 * $lot; $at++
                        }
                    }
                    [Wide]::Store($a0, $y, $out); [Wide]::Store($a1, $y, $out + $lot)
                    $i++; $in += $xStep; $out += $yStep
                }
                $g += 2
            }
            if ($g -lt $groups) {      # an odd group of outputs at the end
                [long]$k0 = [long]$g * $lot * $many * $ins + ([long]$t0 * $ins + $n0) * $lot
                [long]$out = $yAt + $g * $lot; [long]$in = $xAt + $n0; [int]$i = 0; [int]$t = 0; [long]$k = 0; [long]$at = 0; [long]$end = 0
                while ($i + 6 -le $count) {
                    if ($t0 + $n0 -gt 0) {
                        $a0 = [Wide]::Load($y, $out); $b0 = [Wide]::Load($y, $out + $z1); $c0 = [Wide]::Load($y, $out + $z2)
                        $d0 = [Wide]::Load($y, $out + $z3); $e0 = [Wide]::Load($y, $out + $z4); $f0 = [Wide]::Load($y, $out + $z5)
                    } else {
                        if ($bias.Length -gt 0) { $a0 = [Wide]::Load($bias, $g * $lot) } else { $a0 = [Wide]::Create(0) }
                        $b0 = $a0; $c0 = $a0; $d0 = $a0; $e0 = $a0; $f0 = $a0
                    }
                    $k = $k0
                    for ($t = $t0; $t -lt $t1; $t++) {
                        $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                        while ($at -lt $end) {
                            $w0 = [Wide]::Load($w, $k)
                            $a0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at]), $w0, $a0); $b0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at + $s1]), $w0, $b0)
                            $c0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at + $s2]), $w0, $c0); $d0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at + $s3]), $w0, $d0)
                            $e0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at + $s4]), $w0, $e0); $f0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at + $s5]), $w0, $f0)
                            $k += $lot; $at++
                        }
                    }
                    [Wide]::Store($a0, $y, $out); [Wide]::Store($b0, $y, $out + $z1); [Wide]::Store($c0, $y, $out + $z2)
                    [Wide]::Store($d0, $y, $out + $z3); [Wide]::Store($e0, $y, $out + $z4); [Wide]::Store($f0, $y, $out + $z5)
                    $i += 6; $in += 6 * $xStep; $out += 6 * $yStep
                }
                while ($i -lt $count) {
                    if ($t0 + $n0 -gt 0) { $a0 = [Wide]::Load($y, $out) } elseif ($bias.Length -gt 0) { $a0 = [Wide]::Load($bias, $g * $lot) } else { $a0 = [Wide]::Create(0) }
                    $k = $k0
                    for ($t = $t0; $t -lt $t1; $t++) {
                        $at = $in + $taps[$t]; $end = $at + $n1 - $n0
                        while ($at -lt $end) { $a0 = [Wide]::FusedMultiplyAdd([Wide]::Create($x[$at]), [Wide]::Load($w, $k), $a0); $k += $lot; $at++ }
                    }
                    [Wide]::Store($a0, $y, $out)
                    $i++; $in += $xStep; $out += $yStep
                }
            }
        }
    }
})

# ---- exp, sigmoid and GELU ----
# x becomes exp((x - less) * scale), and the sum of it goes to total[slot].
# exp(v) = 2^n * exp(rest): the whole power of two goes straight into the exponent bits, the rest is a short series.
[LoopCompiler]::Add('Set-Shares', {
    param([float[]]$x, [long]$at, [long]$count, [float]$less, [float]$scale, [float[]]$total, [int]$slot)
    [Wide]$lo = [Wide]::Create(-87); [Wide]$one = [Wide]::Create(1); [Wide]$cut = [Wide]::Create($less); [Wide]$by = [Wide]::Create($scale); [Wide]$sum = [Wide]::Create(0)
    for ([long]$i = $at; $i -lt $at + $count; $i += [Wide]::Count) {
        [Wide]$v = [Wide]::Max(([Wide]::Load($x, $i) - $cut) * $by, $lo)
        [Wide]$n = [Wide]::Floor([Wide]::FusedMultiplyAdd($v, [Wide]::Create(1.4426950408889634), [Wide]::Create(0.5)))
        [Wide]$r = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-0.693145751953125), $v)
        $r = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-1.428606820309417e-6), $r)
        [Wide]$p = [Wide]::FusedMultiplyAdd($r, [Wide]::Create(0.0013888889), [Wide]::Create(0.008333334))
        $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.041666668)); $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.16666667))
        $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.5)); $p = [Wide]::FusedMultiplyAdd($p, $r, $one); $p = [Wide]::FusedMultiplyAdd($p, $r, $one)
        [Wide]$two = [Wide]::AsSingle([Wide]::ShiftLeft([Wide]::ConvertToInt32($n + [Wide]::Create(127)), 23))
        $p = $p * $two; $sum += $p; [Wide]::Store($p, $x, $i)
    }
    $total[$slot] = [Wide]::Sum($sum)
})
# x becomes gelu(x). ConvertTo-DemucsModel says where the polynomial comes from.
[LoopCompiler]::Add('Set-Gelu', {
    param([float[]]$x, [long]$at, [long]$count, [float[]]$poly)
    [Wide]$lo = [Wide]::Create(-87); [Wide]$one = [Wide]::Create(1); [Wide]$zero = [Wide]::Create(0)
    for ([long]$i = $at; $i -lt $at + $count; $i += [Wide]::Count) {
        [Wide]$v = [Wide]::Load($x, $i); [Wide]$a = [Wide]::Abs($v)
        [Wide]$u = [Wide]::Create(2) / [Wide]::FusedMultiplyAdd($a, [Wide]::Create(0.33333334), $one) - $one
        [Wide]$s = [Wide]::Create($poly[$poly.Length - 1])
        for ([int]$k = $poly.Length - 2; $k -ge 0; $k--) { $s = [Wide]::FusedMultiplyAdd($s, $u, [Wide]::Create($poly[$k])) }
        [Wide]$e = [Wide]::Max($a * $a * [Wide]::Create(-0.5), $lo)
        [Wide]$n = [Wide]::Floor([Wide]::FusedMultiplyAdd($e, [Wide]::Create(1.4426950408889634), [Wide]::Create(0.5)))
        [Wide]$r = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-0.693145751953125), $e)
        $r = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-1.428606820309417e-6), $r)
        [Wide]$p = [Wide]::FusedMultiplyAdd($r, [Wide]::Create(0.0013888889), [Wide]::Create(0.008333334))
        $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.041666668)); $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.16666667))
        $p = [Wide]::FusedMultiplyAdd($p, $r, [Wide]::Create(0.5)); $p = [Wide]::FusedMultiplyAdd($p, $r, $one); $p = [Wide]::FusedMultiplyAdd($p, $r, $one)
        [Wide]$two = [Wide]::AsSingle([Wide]::ShiftLeft([Wide]::ConvertToInt32($n + [Wide]::Create(127)), 23))
        [Wide]::Store([Wide]::Max($v, $zero) - $a * $s * $p * $two, $x, $i)
    }
})
# r = r * keep + scale * a * sigmoid(b), where a and b are the two halves of each place in x. x is used up.
[LoopCompiler]::Add('Add-Gated', {
    param([float[]]$x, [long]$at, [int]$half, [int]$count, [float[]]$scale, [float]$keep, [float[]]$r, [long]$rAt)
    [int]$lot = [Wide]::Count; [Wide]$one = [Wide]::Create(1); [Wide]$lo = [Wide]::Create(-87); [Wide]$hi = [Wide]::Create(87); [Wide]$k = [Wide]::Create($keep)
    for ([int]$c = 0; $c -lt $count; $c++) {
        for ([int]$j = 0; $j -lt $half; $j += $lot) {
            [Wide]$e = [Wide]::Min([Wide]::Max([Wide]::Create(0) - [Wide]::Load($x, $at + $half + $j), $lo), $hi)
            [Wide]$n = [Wide]::Floor([Wide]::FusedMultiplyAdd($e, [Wide]::Create(1.4426950408889634), [Wide]::Create(0.5)))
            [Wide]$q = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-0.693145751953125), $e)
            $q = [Wide]::FusedMultiplyAdd($n, [Wide]::Create(-1.428606820309417e-6), $q)
            [Wide]$p = [Wide]::FusedMultiplyAdd($q, [Wide]::Create(0.0013888889), [Wide]::Create(0.008333334))
            $p = [Wide]::FusedMultiplyAdd($p, $q, [Wide]::Create(0.041666668)); $p = [Wide]::FusedMultiplyAdd($p, $q, [Wide]::Create(0.16666667))
            $p = [Wide]::FusedMultiplyAdd($p, $q, [Wide]::Create(0.5)); $p = [Wide]::FusedMultiplyAdd($p, $q, $one); $p = [Wide]::FusedMultiplyAdd($p, $q, $one)
            [Wide]$two = [Wide]::AsSingle([Wide]::ShiftLeft([Wide]::ConvertToInt32($n + [Wide]::Create(127)), 23))
            [Wide]$a = [Wide]::Load($x, $at + $j) / [Wide]::FusedMultiplyAdd($p, $two, $one)
            if ($keep -eq 0) { [Wide]::Store($a, $r, $rAt + $j) } else { [Wide]::Store([Wide]::FusedMultiplyAdd($a, [Wide]::Load($scale, $j), [Wide]::Load($r, $rAt + $j)), $r, $rAt + $j) }
        }
        $at += 2 * $half; $rAt += $half
    }
})
[LoopCompiler]::Add('Gelu', {
    param([float[]]$x, [long]$at, [long]$row, [int]$step, [int]$cols, [int]$tiles, [float[]]$poly, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48
        Set-Gelu $x ($at + $r * $row + [long]$c * $step) ([long]$step * [Math]::Min(48, $cols - $c)) $poly
    }
})
# ---- normalising ----
# Adds up each tile, and its squares. Sums stay short in 32 bits and are joined in 64.
[LoopCompiler]::Add('Measure-Tile', {
    param([float[]]$x, [long]$p, [long]$count, [double[]]$sums, [int]$i)
    [int]$lot = [Wide]::Count; [long]$end = $p + $count; [double]$sum = 0; [double]$square = 0
    while ($p + $lot -le $end) {
        [Wide]$s = [Wide]::Create(0); [Wide]$q = $s; [long]$stop = [Math]::Min($end, $p + 32 * $lot)
        while ($p + $lot -le $stop) { [Wide]$v = [Wide]::Load($x, $p); $s += $v; $q = [Wide]::FusedMultiplyAdd($v, $v, $q); $p += $lot }
        $sum += [Wide]::Sum($s); $square += [Wide]::Sum($q)
    }
    while ($p -lt $end) { [double]$one = $x[$p]; $sum += $one; $square += $one * $one; $p++ }
    $sums[2 * $i] = $sum; $sums[2 * $i + 1] = $square
})
[LoopCompiler]::Add('Measure-Tiles', {
    param([float[]]$x, [long]$at, [long]$row, [int]$step, [int]$cols, [int]$tiles, [double[]]$sums, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48
        Measure-Tile $x ($at + $r * $row + [long]$c * $step) ([long]$step * [Math]::Min(48, $cols - $c)) $sums $i
    }
})
# Joins the tiles of each group into its mean and variance.
[LoopCompiler]::Add('Join-Tiles', {
    param([double[]]$sums, [int]$tiles, [double]$count, [double[]]$mean, [double[]]$variance, [int]$from, [int]$to)
    for ([int]$g = $from; $g -lt $to; $g++) {
        [double]$sum = 0; [double]$square = 0
        for ([int]$i = $g * $tiles; $i -lt ($g + 1) * $tiles; $i++) { $sum += $sums[2 * $i]; $square += $sums[2 * $i + 1] }
        $mean[$g] = $sum / $count; $variance[$g] = $square / $count - $mean[$g] * $mean[$g]
    }
})
# x = (x - mean) / deviation * weight + bias, tile by tile, and then what follows while the tile is still at hand:
# 1 is GELU, 2 is the gate that adds to the residual, 0 is nothing. $perGroup is how many rows share a mean.
[LoopCompiler]::Add('Normalize', {
    param([float[]]$x, [long]$at, [long]$row, [int]$step, [int]$cols, [int]$tiles, [double[]]$mean, [double[]]$variance, [int]$perGroup, [float[]]$w, [float[]]$b,
        [int]$then, [float[]]$poly, [float[]]$scale, [float[]]$y, [long]$yAt, [long]$yRow, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48; [int]$g = [Math]::Floor($r / $perGroup); [int]$n = [Math]::Min(48, $cols - $c)
        [Wide]$m = [Wide]::Create([float]$mean[$g]); [Wide]$d = [Wide]::Create([float](1.0 / [Math]::Sqrt($variance[$g] + 0.00001)))
        [long]$start = $at + $r * $row + [long]$c * $step; [long]$p = $start
        for ([int]$k = 0; $k -lt $n; $k++) {
            for ([int]$j = 0; $j -lt $step; $j += $lot) { [Wide]::Store([Wide]::FusedMultiplyAdd(([Wide]::Load($x, $p + $j) - $m) * $d, [Wide]::Load($w, $j), [Wide]::Load($b, $j)), $x, $p + $j) }
            $p += $step
        }
        if ($then -eq 1) { Set-Gelu $x $start ([long]$step * $n) $poly }
        if ($then -eq 2) { [int]$half = $step -shr 1; Add-Gated $x $start $half $n $scale 1 $y ($yAt + $r * $yRow + [long]$c * $half) }
    }
})
# One round of the residual branch on the spectrogram side, a whole row at a time. Rows don't hear each other here, so a row can go through
# all of it without leaving the nearest cache.
[LoopCompiler]::Add('Residual-Row', {
    param([float[]]$x, [long]$at, [long]$row, [int]$step, [int]$cols, [int]$channels, [int[]]$taps, [float[]]$w1, [float[]]$b1, [float[]]$nw1, [float[]]$nb1,
        [float[]]$w2, [float[]]$b2, [float[]]$nw2, [float[]]$nb2, [float[]]$scale, [float[]]$poly, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count; [int]$small = $b1.Length; [int]$tiles = [Math]::Ceiling($cols / 48); [int[]]$tap = [int[]]::new(1); [double[]]$sums = [double[]]::new(2 * $tiles)
    [double[]]$mean = [double[]]::new(1); [double[]]$variance = [double[]]::new(1); [float[]]$h = [float[]]::new($cols * $small); [float[]]$y = [float[]]::new($cols * 2 * $step)
    for ([int]$r = $from; $r -lt $to; $r++) {
        [long]$p = $at + $r * $row; [int]$t = 0; [int]$c = 0; [int]$n = 0
        for ($t = 0; $t -lt $tiles; $t++) {
            $c = $t * 48; $n = [Math]::Min(48, $cols - $c)
            Mix-Tile $x ($p + [long]$c * $step) $step $taps $step $w1 $b1 $h ([long]$c * $small) $small $n ([int]($small / $lot)); Measure-Tile $h ([long]$c * $small) ([long]$small * $n) $sums $t
        }
        Join-Tiles $sums $tiles ([double]($cols * ($channels -shr 3))) $mean $variance 0 1
        Normalize $h 0 0 $small $cols $tiles $mean $variance 1 $nw1 $nb1 1 $poly $scale $h 0 0 0 $tiles
        for ($t = 0; $t -lt $tiles; $t++) {
            $c = $t * 48; $n = [Math]::Min(48, $cols - $c)
            Mix-Tile $h ([long]$c * $small) $small $tap ($channels -shr 3) $w2 $b2 $y ([long]$c * 2 * $step) (2 * $step) $n ([int](2 * $step / $lot)); Measure-Tile $y ([long]$c * 2 * $step) ([long]2 * $step * $n) $sums $t
        }
        Join-Tiles $sums $tiles ([double]($cols * 2 * $channels)) $mean $variance 0 1
        Normalize $y 0 0 (2 * $step) $cols $tiles $mean $variance 1 $nw2 $nb2 2 $poly $scale $x $p 0 0 $tiles
    }
})
# Each place on its own: y = (x - its mean) / its deviation * weight + bias
[LoopCompiler]::Add('Normalize-Tile', {
    param([float[]]$x, [long]$p, [int]$step, [int]$n, [float[]]$w, [float[]]$b, [float[]]$y, [long]$q)
    [int]$lot = [Wide]::Count
    for ([int]$k = 0; $k -lt $n; $k++) {
        [Wide]$s = [Wide]::Create(0); [int]$j = 0
        for ($j = 0; $j -lt $step; $j += $lot) { $s += [Wide]::Load($x, $p + $j) }
        [Wide]$m = [Wide]::Create([Wide]::Sum($s) / [float]$step); $s = [Wide]::Create(0)
        for ($j = 0; $j -lt $step; $j += $lot) { [Wide]$v = [Wide]::Load($x, $p + $j) - $m; $s = [Wide]::FusedMultiplyAdd($v, $v, $s) }
        [Wide]$d = [Wide]::Create([float]1 / [MathF]::Sqrt([Wide]::Sum($s) / [float]$step + 0.00001))
        for ($j = 0; $j -lt $step; $j += $lot) { [Wide]::Store([Wide]::FusedMultiplyAdd(([Wide]::Load($x, $p + $j) - $m) * $d, [Wide]::Load($w, $j), [Wide]::Load($b, $j)), $y, $q + $j) }
        $p += $step; $q += $step
    }
})
# x = x + y * scale, place by place
[LoopCompiler]::Add('Add-Tile', {
    param([float[]]$x, [long]$p, [float[]]$y, [long]$q, [int]$step, [int]$n, [float[]]$scale)
    for ([int]$k = 0; $k -lt $n; $k++) {
        for ([int]$j = 0; $j -lt $step; $j += [Wide]::Count) { [Wide]::Store([Wide]::FusedMultiplyAdd([Wide]::Load($y, $q + $j), [Wide]::Load($scale, $j), [Wide]::Load($x, $p + $j)), $x, $p + $j) }
        $p += $step; $q += $step
    }
})
[LoopCompiler]::Add('Normalize-Places', {
    param([float[]]$x, [long]$xAt, [long]$xRow, [int]$step, [int]$cols, [int]$tiles, [float[]]$w, [float[]]$b, [float[]]$y, [long]$yAt, [long]$yRow, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48
        Normalize-Tile $x ($xAt + $r * $xRow + [long]$c * $step) $step ([Math]::Min(48, $cols - $c)) $w $b $y ($yAt + $r * $yRow + [long]$c * $step)
    }
})
[LoopCompiler]::Add('Add-Scaled', {
    param([float[]]$x, [long]$xAt, [long]$xRow, [float[]]$y, [long]$yAt, [long]$yRow, [int]$step, [int]$cols, [int]$tiles, [float[]]$scale, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48
        Add-Tile $x ($xAt + $r * $xRow + [long]$c * $step) $y ($yAt + $r * $yRow + [long]$c * $step) $step ([Math]::Min(48, $cols - $c)) $scale
    }
})
# The second half of a transformer layer. Every place is worked out alone, so all of it happens to one tile before the next:
# add what attention brought, normalise, widen to 1536, GELU, narrow to 384, add, and add the tile up for the last normalisation.
[LoopCompiler]::Add('Feed-Forward', {
    param([float[]]$x, [long]$at, [long]$row, [int]$cols, [float[]]$heard, [long]$hAt, [long]$hRow, [float[]]$outW, [float[]]$outB, [float[]]$scale1, [float[]]$nw, [float[]]$nb,
        [float[]]$w1, [float[]]$b1, [float[]]$poly, [float[]]$w2, [float[]]$b2, [float[]]$scale2, [double[]]$sums, [int]$from, [int]$to)
    [int]$tiles = [Math]::Ceiling($cols / 84); [int[]]$tap = [int[]]::new(1); [float[]]$narrow = [float[]]::new(84 * 384); [float[]]$broad = [float[]]::new(84 * 1536); [int]$lot = [Wide]::Count
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 84; [int]$n = [Math]::Min(84, $cols - $c); [long]$p = $at + $r * $row + [long]$c * 384
        Mix-Tile $heard ($hAt + $r * $hRow + [long]$c * 384) 384 $tap 384 $outW $outB $narrow 0 384 $n ([int](384 / $lot))
        Add-Tile $x $p $narrow 0 384 $n $scale1
        Normalize-Tile $x $p 384 $n $nw $nb $narrow 0
        Mix-Tile $narrow 0 384 $tap 384 $w1 $b1 $broad 0 1536 $n ([int](1536 / $lot))
        Set-Gelu $broad 0 ([long]1536 * $n) $poly
        Mix-Tile $broad 0 1536 $tap 1536 $w2 $b2 $narrow 0 384 $n ([int](384 / $lot))
        Add-Tile $x $p $narrow 0 384 $n $scale2
        Measure-Tile $x $p ([long]384 * $n) $sums $i
    }
})
# The loops below split a grid of rows and columns into tiles, 48 columns wide unless told otherwise. Piece i of the work is one tile.
# Mix also does what comes right after, while the tile is still in the nearest cache: 1 is GELU, 2 is the gate, 3 adds the tile up for
# Join-Tiles, 0 is nothing.
[LoopCompiler]::Add('Mix', {
    param([float[]]$x, [long]$xAt, [long]$xRow, [int]$xStep, [int[]]$taps, [int]$ins, [float[]]$w, [float[]]$bias,
        [float[]]$y, [long]$yAt, [long]$yRow, [int]$yStep, [int]$groups, [int]$cols, [int]$wide, [int]$then, [float[]]$poly, [double[]]$sums, [int]$from, [int]$to)
    [int]$tiles = [Math]::Ceiling($cols / $wide); [int]$full = $groups * [Wide]::Count; [float[]]$spare = [float[]]::new(0)
    if ($then -eq 2) { $spare = [float[]]::new($wide * $full) }
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * $wide; [int]$n = [Math]::Min($wide, $cols - $c)
        [long]$in = $xAt + $r * $xRow + [long]$c * $xStep; [long]$out = $yAt + $r * $yRow + [long]$c * $yStep
        if ($then -eq 2) { Mix-Tile $x $in $xStep $taps $ins $w $bias $spare 0 $full $n $groups; Add-Gated $spare 0 $yStep $n $spare 0 $y $out }
        else { Mix-Tile $x $in $xStep $taps $ins $w $bias $y $out $yStep $n $groups }
        if ($then -eq 1) { Set-Gelu $y $out ([long]$yStep * $n) $poly }
        if ($then -eq 3) { Measure-Tile $y $out ([long]$yStep * $n) $sums $i }
    }
})

# x = (x - mean) * factor
[LoopCompiler]::Add('Shift-Level', {
    param([float[]]$x, [long]$at, [long]$row, [int]$step, [int]$cols, [int]$tiles, [float]$mean, [float]$factor, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$r = [Math]::Floor($i / $tiles); [int]$c = ($i - $r * $tiles) * 48; [long]$p = $at + $r * $row + [long]$c * $step
        [long]$end = $p + [long]$step * [Math]::Min(48, $cols - $c); while ($p -lt $end) { $x[$p] = ($x[$p] - $mean) * $factor; $p++ }
    }
})
# ---- attention ----
# Lays keys and values out like weights, one head at a time, so that Mix-Tile can use them: place becomes output for keys, input for values.
[LoopCompiler]::Add('Lay-Out', {
    param([float[]]$x, [long]$at, [long]$row, [int]$cols, [int]$places, [int]$padded, [float[]]$keys, [float[]]$values, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count
    for ([int]$h = $from; $h -lt $to; $h++) {
        [long]$k = [long]$h * 48 * $padded; [long]$v = [long]$h * 48 * $places
        for ([int]$s = 0; $s -lt $places; $s++) {
            [int]$r = [Math]::Floor($s / $cols); [long]$p = $at + $r * $row + [long]($s - $r * $cols) * 768 + $h * 48
            [int]$g = $s -shr 5; [int]$size = 32      # keys lie in groups of 32 places, whatever the width
            if ($lot -lt 16) { $size = 2 * $lot; $g = [Math]::Floor($s / $size) }
            [int]$lane = $s - $g * $size; [long]$q = $k + [long]$g * $size * 48 + $lane
            for ([int]$i = 0; $i -lt 48; $i++) { $keys[$q] = $x[$p + $i]; $q += $size }
            for ([int]$i = 0; $i -lt 48; $i++) {
                [int]$group = [Math]::Floor($i / (2 * $lot)); [int]$first = $group * 2 * $lot; [int]$span = [Math]::Min(2 * $lot, 48 - $first)
                $values[$v + [long]$first * $places + [long]$s * $span + $i - $first] = $x[$p + 384 + $i]
            }
        }
    }
})
# Eight heads. For a few places at a time: compare the query with every key, turn that into shares that add up to one, and mix the values.
[LoopCompiler]::Add('Attend', {
    param([float[]]$x, [long]$xAt, [long]$xRow, [float[]]$keys, [float[]]$values, [int]$places, [int]$padded, [float[]]$y, [long]$yAt, [long]$yRow, [int]$cols, [int]$tiles, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count; [int[]]$tap = [int[]]::new(1); [float[]]$none = [float[]]::new(0); [float[]]$share = [float[]]::new(24 * $padded)
    [float[]]$k = [float[]]::new(48 * $padded); [float[]]$u = [float[]]::new(48 * $places); [float[]]$total = [float[]]::new(24)
    [int]$had = -1
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$h = [Math]::Floor($i / $tiles); [int]$rest = $i - $h * $tiles; [int]$perRow = [Math]::Ceiling($cols / 24)
        [int]$r = [Math]::Floor($rest / $perRow); [int]$c = ($rest - $r * $perRow) * 24; [int]$n = [Math]::Min(24, $cols - $c)
        if ($h -ne $had) {
            [Array]::Copy($keys, [long]$h * 48 * $padded, $k, [long]0, [long]48 * $padded); [Array]::Copy($values, [long]$h * 48 * $places, $u, [long]0, [long]48 * $places); $had = $h
        }
        Mix-Tile $x ($xAt + $r * $xRow + [long]$c * 384 + $h * 48) 384 $tap 48 $k $none $share 0 $padded $n ([int]($padded / $lot))
        for ([int]$q = 0; $q -lt $n; $q++) {
            [long]$at = [long]$q * $padded; [long]$j = 0; [long]$end = $at + $places
            for ($j = $end; $j -lt $at + $padded; $j++) { $share[$j] = -1e30 }
            [Wide]$top = [Wide]::Create(-1e30); for ($j = $at; $j -lt $at + $padded; $j += $lot) { $top = [Wide]::Max($top, [Wide]::Load($share, $j)) }
            [float]$most = -1e30; for ([int]$l = 0; $l -lt $lot; $l++) { $most = [Math]::Max($most, [Wide]::GetElement($top, $l)) }
            Set-Shares $share $at $padded $most 0.14433756729740643 $total $q
        }
        [long]$out = $yAt + $r * $yRow + [long]$c * 384 + $h * 48
        Mix-Tile $share 0 $padded $tap $places $u $none $y $out 384 $n ([int](48 / $lot))
        for ([int]$q = 0; $q -lt $n; $q++) {      # now make the shares add up to one
            [Wide]$over = [Wide]::Create([float]1 / $total[$q]); for ([long]$j = $out; $j -lt $out + 48; $j += $lot) { [Wide]::Store([Wide]::Load($y, $j) * $over, $y, $j) }
            $out += 384
        }
    }
})

# ---- Fourier ----
# A 4096 point transform of [Wide]::Count signals side by side, six rounds of four-way butterflies. Swap re and im to go backwards.
[LoopCompiler]::Add('Transform', {
    param([float[]]$re, [float[]]$im, [float[]]$re2, [float[]]$im2, [float[]]$cos, [float[]]$sin)
    [int]$lot = [Wide]::Count; [int]$n = 4096; [int]$s = 1; [float[]]$a = $re; [float[]]$b = $im; [float[]]$c = $re2; [float[]]$d = $im2
    while ($n -gt 1) {
        [int]$m = $n -shr 2
        for ([int]$p = 0; $p -lt $m; $p++) {
            [Wide]$c1 = [Wide]::Create($cos[$p * $s]); [Wide]$s1 = [Wide]::Create($sin[$p * $s])
            [Wide]$c2 = [Wide]::Create($cos[2 * $p * $s]); [Wide]$s2 = [Wide]::Create($sin[2 * $p * $s])
            [Wide]$c3 = [Wide]::Create($cos[3 * $p * $s]); [Wide]$s3 = [Wide]::Create($sin[3 * $p * $s])
            for ([int]$q = 0; $q -lt $s; $q++) {
                [int]$i = ($q + $s * $p) * $lot; [int]$j = $s * $m * $lot; [int]$o = ($q + 4 * $s * $p) * $lot; [int]$t = $s * $lot
                [Wide]$ar = [Wide]::Load($a, $i); [Wide]$ai = [Wide]::Load($b, $i); [Wide]$br = [Wide]::Load($a, $i + $j); [Wide]$bi = [Wide]::Load($b, $i + $j)
                [Wide]$cr = [Wide]::Load($a, $i + 2 * $j); [Wide]$ci = [Wide]::Load($b, $i + 2 * $j); [Wide]$dr = [Wide]::Load($a, $i + 3 * $j); [Wide]$di = [Wide]::Load($b, $i + 3 * $j)
                [Wide]$pr = $ar + $cr; [Wide]$pi = $ai + $ci; [Wide]$mr = $ar - $cr; [Wide]$mi = $ai - $ci
                [Wide]$qr = $br + $dr; [Wide]$qi = $bi + $di; [Wide]$jr = $di - $bi; [Wide]$ji = $br - $dr      # j is i times (b - d)
                [Wide]::Store($pr + $qr, $c, $o); [Wide]::Store($pi + $qi, $d, $o)
                [Wide]$ur = $mr - $jr; [Wide]$ui = $mi - $ji; [Wide]::Store($ur * $c1 + $ui * $s1, $c, $o + $t); [Wide]::Store($ui * $c1 - $ur * $s1, $d, $o + $t)
                $ur = $pr - $qr; $ui = $pi - $qi; [Wide]::Store($ur * $c2 + $ui * $s2, $c, $o + 2 * $t); [Wide]::Store($ui * $c2 - $ur * $s2, $d, $o + 2 * $t)
                $ur = $mr + $jr; $ui = $mi + $ji; [Wide]::Store($ur * $c3 + $ui * $s3, $c, $o + 3 * $t); [Wide]::Store($ui * $c3 - $ur * $s3, $d, $o + 3 * $t)
            }
        }
        [float[]]$swap = $a; $a = $c; $c = $swap; $swap = $b; $b = $d; $d = $swap
        $n = $m; $s = 4 * $s
    }
})
# Sound to spectrogram. Left and right go through one transform as its real and imaginary parts and are told apart afterwards.
# A frame starts every 1024 samples, the first one 1536 before the start; there, and past the end, the sound is mirrored.
[LoopCompiler]::Add('To-Spectrum', {
    param([float[]]$x, [int]$size, [float[]]$window, [float[]]$cos, [float[]]$sin, [float[]]$y, [long]$yAt, [long]$yRow, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count; [float[]]$re = [float[]]::new(4096 * $lot); [float[]]$im = [float[]]::new(4096 * $lot); [float[]]$re2 = [float[]]::new(4096 * $lot); [float[]]$im2 = [float[]]::new(4096 * $lot)
    for ([int]$b = $from; $b -lt $to; $b++) {
        for ([int]$l = 0; $l -lt $lot; $l++) {
            [int]$frame = $b * $lot + $l
            for ([int]$j = 0; $j -lt 4096; $j++) {
                [int]$p = $frame * 1024 - 1536 + $j; if ($p -lt 0) { $p = -$p }; if ($p -ge $size) { $p = 2 * $size - 2 - $p }
                if ($frame -ge 336) { $p = 0 }
                $re[$j * $lot + $l] = $x[2 * $p] * $window[$j]; $im[$j * $lot + $l] = $x[2 * $p + 1] * $window[$j]
            }
        }
        Transform $re $im $re2 $im2 $cos $sin
        for ([int]$k = 0; $k -lt 2048; $k++) {
            [int]$o = $k * $lot; [int]$r = ((4096 - $k) % 4096) * $lot
            for ([int]$l = 0; $l -lt [Math]::Min($lot, 336 - $b * $lot); $l++) {
                [float]$a = $re[$o + $l]; [float]$c = $im[$o + $l]; [float]$d = $re[$r + $l]; [float]$e = $im[$r + $l]; [long]$q = $yAt + $k * $yRow + ($b * $lot + $l) * 4
                $y[$q] = ($a + $d) * 0.5; $y[$q + 1] = ($c - $e) * 0.5; $y[$q + 2] = ($c + $e) * 0.5; $y[$q + 3] = ($d - $a) * 0.5
            }
        }
    }
})
# Spectrogram to windowed frames, for every stem. Frames are numbered 336 to a stem.
[LoopCompiler]::Add('From-Spectrum', {
    param([float[]]$x, [long]$xAt, [long]$xRow, [int]$xStep, [float]$mean, [float]$factor, [float[]]$window, [float[]]$cos, [float[]]$sin, [float[]]$frames, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count; [float[]]$re = [float[]]::new(4096 * $lot); [float[]]$im = [float[]]::new(4096 * $lot); [float[]]$re2 = [float[]]::new(4096 * $lot); [float[]]$im2 = [float[]]::new(4096 * $lot)
    for ([int]$b = $from; $b -lt $to; $b++) {
        for ([int]$k = 0; $k -lt 2048; $k++) {
            [int]$o = $k * $lot; [int]$m = (4096 - $k) * $lot
            for ([int]$l = 0; $l -lt $lot; $l++) {
                [int]$f = $b * $lot + $l; [int]$s = [Math]::Floor($f / 336); [long]$p = $xAt + $k * $xRow + [long]($f - $s * 336) * $xStep + 4 * $s
                [float]$lr = $x[$p] * $factor + $mean; [float]$li = $x[$p + 1] * $factor + $mean; [float]$rr = $x[$p + 2] * $factor + $mean; [float]$ri = $x[$p + 3] * $factor + $mean
                if ($k -eq 0) { $re[$l] = $lr; $im[$l] = $rr }
                else { $re[$o + $l] = $lr - $ri; $im[$o + $l] = $li + $rr; $re[$m + $l] = $lr + $ri; $im[$m + $l] = $rr - $li }
            }
        }
        for ([int]$l = 0; $l -lt $lot; $l++) { $re[2048 * $lot + $l] = 0; $im[2048 * $lot + $l] = 0 }
        Transform $im $re $im2 $re2 $cos $sin
        for ([int]$l = 0; $l -lt $lot; $l++) {
            [long]$q = [long]($b * $lot + $l) * 8192
            for ([int]$j = 0; $j -lt 4096; $j++) { $frames[$q + 2 * $j] = $re[$j * $lot + $l] * $window[$j]; $frames[$q + 2 * $j + 1] = $im[$j * $lot + $l] * $window[$j] }
        }
    }
})
# Overlaps the frames and adds the waveform side, 1024 samples of one stem at a time.
[LoopCompiler]::Add('Join-Sides', {
    param([float[]]$frames, [float[]]$x, [long]$xAt, [int]$xStep, [float]$mean, [float]$factor, [int]$size, [float[]]$stems, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) {
        [int]$s = [Math]::Floor($i / 336); [int]$start = ($i - $s * 336) * 1024
        for ([int]$j = $start; $j -lt [Math]::Min($size, $start + 1024); $j++) {
            [int]$last = ($j + 1536) -shr 10; [float]$left = 0; [float]$right = 0
            for ([int]$f = [Math]::Max(0, $last - 3); $f -le [Math]::Min(335, $last); $f++) {
                [long]$p = [long]($s * 336 + $f) * 8192 + 2 * ($j + 1536 - $f * 1024); $left += $frames[$p]; $right += $frames[$p + 1]
            }
            [long]$q = $xAt + [long]$j * $xStep + 2 * $s; [long]$o = 2 * ([long]$s * $size + $j)
            $stems[$o] = $left + $x[$q] * $factor + $mean; $stems[$o + 1] = $right + $x[$q + 1] * $factor + $mean
        }
    }
})
# Adds a piece of a stem into the song, and its weight to the total.
[LoopCompiler]::Add('Blend', {
    param([float[]]$piece, [int]$size, [float[]]$song, [long]$length, [long]$at, [int]$skip, [int]$count, [int]$from, [int]$to)
    for ([int]$s = $from; $s -lt $to; $s++) {
        for ([int]$i = 0; $i -lt $count; $i++) {
            [float]$w = [float][Math]::Min($i + 1, $size - $i) / [float]($size -shr 1); [long]$o = 2 * ($s * $length + $at + $i); [long]$p = 2 * ([long]$s * $size + $skip + $i)
            $song[$o] += $piece[$p] * $w; $song[$o + 1] += $piece[$p + 1] * $w
        }
    }
})
[LoopCompiler]::Add('Set-Total', { param([float[]]$total, [long]$at, [int]$size, [int]$from, [int]$to)
    for ([int]$i = $from; $i -lt $to; $i++) { $total[$at + $i] += [float][Math]::Min($i + 1, $size - $i) / [float]($size -shr 1) } })
[LoopCompiler]::Add('Finish', { param([float[]]$song, [float[]]$total, [int]$length, [float]$mean, [float]$factor, [int]$from, [int]$to)
    for ([int]$s = $from; $s -lt $to; $s++) { for ([int]$i = 0; $i -lt $length; $i++) { [long]$o = 2 * ([long]$s * $length + $i); $song[$o] = $song[$o] / $total[$i] * $factor + $mean; $song[$o + 1] = $song[$o + 1] / $total[$i] * $factor + $mean } } })
[LoopCompiler]::Add('Pack', {
    param([float[]]$w, [long]$wAt, [int]$ins, [int]$outs, [int]$halves, [int]$padded, [float[]]$to2, [int]$from, [int]$to)
    [int]$lot = [Wide]::Count; [int]$half = $padded / $halves; [int]$real = $outs / $halves
    for ([int]$n = $from; $n -lt $to; $n++) {
        for ([int]$o = 0; $o -lt $outs; $o++) {
            [int]$h = [Math]::Floor($o / $real); [int]$p = $h * $half + $o - $h * $real
            [int]$first = [int][Math]::Floor($p / (2 * $lot)) * 2 * $lot; [int]$span = [Math]::Min(2 * $lot, $padded - $first)
            $to2[[long]$first * $ins + [long]$n * $span + $p - $first] = $w[$wAt + [long]$n * $outs + $o]
        }
    }
})

# ==============================================================================================================================
# 3. The layers
# ==============================================================================================================================

# A grid of rows (frequencies; the waveform side has one) by columns (time), each place holding its channels side by side.
# There are zeros around it, so that a layer may look past the edge. A grid is used again for the next one of the same shape. Nothing ever
# writes on the edge, so it stays zero.
class Grid {
    [float[]] $V; [int] $Rows; [int] $Cols; [int] $Step; [long] $At; [long] $Row; [int] $Tiles; [string] $Kind
    static [Collections.Generic.Dictionary[string, Collections.Generic.Stack[float[]]]] $Spare = [Collections.Generic.Dictionary[string, Collections.Generic.Stack[float[]]]]::new()
    [void] Room([string]$shape, [int]$size) {
        $this.Kind = $shape; $stack = $null
        if ([Grid]::Spare.TryGetValue($shape, [ref]$stack) -and $stack.Count) { $this.V = $stack.Pop() } else { $this.V = [float[]]::new($size) }
    }
    [void] Free() {
        if (-not [Grid]::Spare.ContainsKey($this.Kind)) { [Grid]::Spare[$this.Kind] = [Collections.Generic.Stack[float[]]]::new() }
        [Grid]::Spare[$this.Kind].Push($this.V); $this.V = $null
    }
}
function Get-Padded([int]$n) { return [int]([Math]::Ceiling($n / $wide) * $wide) }
function New-Grid([int]$rows, [int]$cols, [int]$step) {
    $g = [Grid]::new(); $g.Rows = $rows; $g.Cols = $cols; $g.Step = $step; $g.Tiles = [Math]::Ceiling($cols / 48)
    $edge = if ($rows -gt 1) { 2 } else { 0 }; $g.Row = [long]($cols + 16) * $step; $g.At = $edge * $g.Row + 8 * $step
    $g.Room("$rows by $cols by $step", ($rows + 2 * $edge) * $g.Row); return $g
}
# plain room for numbers, with no edges
function New-Room([int]$size) { $g = [Grid]::new(); $g.Room("room $size", $size); return $g }

# ---- the model file ----
class Mixer { [float[]] $Weight; [float[]] $Bias; [int] $Ins; [int] $Step }
class ModelFile {
    [byte[]] $Raw; [hashtable] $Index; [int] $Start
    ModelFile([string]$path) {
        $this.Raw = [IO.File]::ReadAllBytes($path); $size = [int][BitConverter]::ToUInt64($this.Raw, 0); $this.Start = 8 + $size
        $this.Index = @{}      # one line a table: its name, its sizes, and where it starts and ends, in bytes
        foreach ($line in [Text.Encoding]::UTF8.GetString($this.Raw, 8, $size).Trim() -split "`n") { $c = $line -split "`t"; $this.Index[$c[0]] = @{ shape = [int[]]($c[1] -split ','); data_offsets = [long[]]$c[2, 3] } }
    }
    [float[]] Read([string]$name) {
        $e = $this.Index[$name]; if (-not $e) { throw "The model has no $name. Delete it, and it is made again." }
        $from, $to = $e.data_offsets; $x = [float[]]::new(($to - $from) / 4); [Buffer]::BlockCopy($this.Raw, $this.Start + $from, $x, 0, $to - $from); return $x
    }
}
$file = $null
# One number a channel, with each half padded to a whole number of wide groups.
function Read-Channels([string]$name, [int]$halves = 1) {
    $x = $file.Read($name); $n = $x.Length / $halves; $padded = Get-Padded $n; $y = [float[]]::new($halves * $padded)
    for ($h = 0; $h -lt $halves; $h++) { [Array]::Copy($x, $h * $n, $y, $h * $padded, $n) }
    return , $y
}
function Read-Mixer([string]$name, [int]$places, [int]$halves = 1) {
    $w = $file.Read("$name.weight"); $shape = $file.Index["$name.weight"].shape; $outs = $shape[-1]; $rows = $shape[-2]
    $padded = $halves * (Get-Padded ($outs / $halves)); $bias = Read-Channels "$name.bias" $halves
    $all = for ($p = 0; $p -lt $w.Length / $rows / $outs; $p++) {
        $m = [Mixer]::new(); $m.Ins = $rows / $places; $m.Step = $padded; $m.Bias = $bias; $m.Weight = [float[]]::new($rows * $padded)
        Invoke-Loop Pack $rows @($w, ([long]$p * $rows * $outs), $rows, $outs, $halves, $padded, $m.Weight); $m
    }
    return $all
}

function Import-Model([string]$path) {
    $script:file = [ModelFile]::new($path); $m = @{}
    $residual = { param($n) foreach ($i in 0, 1) {
        $q = "$n.dconv.layers.$i"; $m["$q.0"] = Read-Mixer "$q.0" 3; $m["$q.3"] = Read-Mixer "$q.3" 1 2; $m["$q.6"] = Read-Channels "$q.6.scale"
        $m["$q.1"] = @((Read-Channels "$q.1.weight"), (Read-Channels "$q.1.bias")); $m["$q.4"] = @((Read-Channels "$q.4.weight" 2), (Read-Channels "$q.4.bias" 2))
    } }
    foreach ($i in 0..3) {
        foreach ($n in "encoder.$i", "tencoder.$i") { $m["$n.conv"] = Read-Mixer "$n.conv" 8; $m["$n.rewrite"] = Read-Mixer "$n.rewrite" 1 2; & $residual $n }
        foreach ($n in "decoder.$i", "tdecoder.$i") { $m["$n.rewrite"] = Read-Mixer "$n.rewrite" $(if ($n[0] -eq 't') { 3 } else { 9 }) 2; $m["$n.conv_tr"] = @(Read-Mixer "$n.conv_tr" 2); & $residual $n }
    }
    foreach ($n in 'norm_in', 'norm_in_t') { $m[$n] = @((Read-Channels "crosstransformer.$n.weight"), (Read-Channels "crosstransformer.$n.bias")) }
    foreach ($i in 0..4) { foreach ($side in 'layers', 'layers_t') {
        $n = "crosstransformer.$side.$i"; $a = if ($i % 2) { 'cross_attn' } else { 'self_attn' }
        foreach ($k in 'norm1', 'norm2', 'norm_out') { $m["$side.$i.$k"] = @((Read-Channels "$n.$k.weight"), (Read-Channels "$n.$k.bias")) }
        if ($i % 2) { $m["$side.$i.norm3"] = @((Read-Channels "$n.norm3.weight"), (Read-Channels "$n.norm3.bias")) }
        foreach ($k in 'query', 'key_value', 'out_proj') { $m["$side.$i.$k"] = Read-Mixer "$n.$a.$k" 1 }
        foreach ($k in 'linear1', 'linear2') { $m["$side.$i.$k"] = Read-Mixer "$n.$k" 1 }
        foreach ($k in 'gamma_1', 'gamma_2') { $m["$side.$i.$k"] = $file.Read("$n.$k.scale") }
    } }
    foreach ($k in 'fourier.window', 'fourier.window_back', 'fourier.cos', 'fourier.sin', 'gelu', 'positions', 'positions_t') { $m[$k] = $file.Read($k) }
    # the frequency table as a grid with one column would need spreading; spread it here, once
    $e = $file.Read('freq_emb'); $g = New-Grid 512 336 48
    for ($f = 0; $f -lt 512; $f++) { for ($t = 0; $t -lt 336; $t++) { [Array]::Copy($e, $f * 48, $g.V, $g.At + $f * $g.Row + $t * 48, 48) } }
    $m['freq_emb'] = $g; $m['ones'] = [float[]]::new(768); [Array]::Fill($m['ones'], [float]1)
    $script:file = $null
    return $m
}

# ---- layers, on grids ----
# y[row, col] = mix of the places of x that $taps names. Rows and columns of x advance by $down and $along.
$noSums = [double[]]::new(0)
function Invoke-Mix([Grid]$x, [Mixer]$by, [int[]]$taps, [Grid]$y, [int]$down = 1, [int]$along = 1, [int]$then = 0, [double[]]$sums = $noSums) {
    $tile = if ($by.Weight.Length -gt 100000 -and $taps.Count -eq 1 -and $then -ne 3) { 168 } else { 48 }      # big tables are worth using longer once they are at hand
    Invoke-Loop Mix ($y.Rows * [int][Math]::Ceiling($y.Cols / $tile)) @($x.V, $x.At, ($down * $x.Row), ($along * $x.Step), $taps, $by.Ins, $by.Weight, $by.Bias, $y.V, $y.At, $y.Row, $y.Step, [int]($by.Step / $wide), $y.Cols, $tile, $then, $m['gelu'], $sums)
}
function Measure-Level([Grid]$x, [int]$channels, [bool]$byRow) {
    $groups = if ($byRow) { $x.Rows } else { 1 }; $n = $x.Rows * $x.Tiles; $sums = [double[]]::new(2 * $n)
    Invoke-Loop Measure-Tiles $n @($x.V, $x.At, $x.Row, $x.Step, $x.Cols, $x.Tiles, $sums)
    return Join-Level $x $channels $groups $sums
}
function Join-Level([Grid]$x, [int]$channels, [int]$groups, [double[]]$sums) {
    $n = $sums.Length / 2; $mean = [double[]]::new($groups); $var = [double[]]::new($groups)
    Invoke-Loop Join-Tiles $groups @($sums, [int]($n / $groups), [double]([double]$x.Rows / $groups * $x.Cols * $channels), $mean, $var)
    return $mean, $var
}
function Invoke-Gelu([Grid]$x) { Invoke-Loop Gelu ($x.Rows * $x.Tiles) @($x.V, $x.At, $x.Row, $x.Step, $x.Cols, $x.Tiles, $m['gelu']) }
function Add-Grid([Grid]$x, [Grid]$y, [float[]]$scale) { Invoke-Loop Add-Scaled ($x.Rows * $x.Tiles) @($x.V, $x.At, $x.Row, $y.V, $y.At, $y.Row, $x.Step, $x.Cols, $x.Tiles, $scale) }

# Two rounds of: look a little to each side in time through a narrow layer, and add what comes back.
function Invoke-Residual([Grid]$x, [string]$name, [int]$channels) {
    foreach ($i in 0, 1) {
        $q = "$name.dconv.layers.$i"; $reach = ($i + 1) * $x.Step; $one = $m["$q.0"]; $two = $m["$q.3"]
        if ($x.Rows -gt 1) {
            Invoke-Loop Residual-Row $x.Rows @($x.V, $x.At, $x.Row, $x.Step, $x.Cols, $channels, [int[]]@((-$reach), 0, $reach), $one.Weight, $one.Bias, $m["$q.1"][0], $m["$q.1"][1], $two.Weight, $two.Bias, $m["$q.4"][0], $m["$q.4"][1], $m["$q.6"], $m['gelu'])
            continue
        }
        $h = New-Grid $x.Rows $x.Cols $one.Step; $sums = [double[]]::new(2 * $h.Rows * $h.Tiles)
        Invoke-Mix $x $one @((-$reach), 0, $reach) $h 1 1 3 $sums; $mean, $var = Join-Level $h ($channels / 8) $h.Rows $sums
        Invoke-Loop Normalize ($h.Rows * $h.Tiles) @($h.V, $h.At, $h.Row, $h.Step, $h.Cols, $h.Tiles, $mean, $var, 1, $m["$q.1"][0], $m["$q.1"][1], 1, $m['gelu'], $m['ones'], $h.V, $h.At, $h.Row)
        $y = New-Grid $x.Rows $x.Cols $two.Step; $sums = [double[]]::new($sums.Length)
        Invoke-Mix $h $two @(0) $y 1 1 3 $sums; $h.Free(); $mean, $var = Join-Level $y (2 * $channels) $y.Rows $sums
        Invoke-Loop Normalize ($y.Rows * $y.Tiles) @($y.V, $y.At, $y.Row, $y.Step, $y.Cols, $y.Tiles, $mean, $var, 1, $m["$q.4"][0], $m["$q.4"][1], 2, $m['gelu'], $m["$q.6"], $x.V, $x.At, $x.Row); $y.Free()
    }
}
function Invoke-Encoder([Grid]$x, [string]$name, [int]$channels) {
    $by = $m["$name.conv"]; $waveform = $x.Rows -eq 1; $jump = if ($waveform) { $x.Step } else { [int]$x.Row }
    if ($waveform) { $y = New-Grid 1 ([int][Math]::Ceiling($x.Cols / 4)) $by.Step; Invoke-Mix $x $by @(-2..5 | ForEach-Object { $_ * $jump }) $y 1 4 1 }
    else { $y = New-Grid ($x.Rows / 4) $x.Cols $by.Step; Invoke-Mix $x $by @(-2..5 | ForEach-Object { $_ * $jump }) $y 4 1 1 }
    Invoke-Residual $y $name $channels
    $by = $m["$name.rewrite"]; $z = New-Grid $y.Rows $y.Cols ($by.Step / 2); Invoke-Mix $y $by @(0) $z 1 1 2; $y.Free(); return $z
}
function Invoke-Decoder([Grid]$x, [Grid]$skip, [string]$name, [int]$channels, [int]$cols, [bool]$last) {
    $waveform = $x.Rows -eq 1; $row = [int]$x.Row; $c = $x.Step
    Add-Grid $x $skip $m['ones']
    $by = $m["$name.rewrite"]; $y = New-Grid $x.Rows $x.Cols ($by.Step / 2)
    Invoke-Mix $x $by $(if ($waveform) { @((-$c), 0, $c) } else { @(foreach ($r in -1..1) { foreach ($t in -1..1) { $r * $row + $t * $c } }) }) $y 1 1 2
    Invoke-Residual $y $name $channels
    $four = $m["$name.conv_tr"]; $step = $four[0].Step
    if ($waveform) { $z = New-Grid 1 $cols $step; $jump = $c } else { $z = New-Grid (4 * $y.Rows) $cols $step; $jump = $row }
    for ($p = 0; $p -lt 4; $p++) {      # every fourth place of the result, four times over
        $part = [Grid]::new(); $part.V = $z.V; $part.Rows = $y.Rows; $part.Cols = $y.Cols; $part.Step = $step; $part.Row = 4 * $z.Row; $part.At = $z.At + $p * $z.Row
        if ($waveform) { $part.Cols = [Math]::Ceiling(($cols - $p) / 4); $part.Step = 4 * $step; $part.Row = $z.Row; $part.At = $z.At + $p * $step }
        $part.Tiles = [Math]::Ceiling($part.Cols / 48)
        Invoke-Mix $y $four[$p] $(if ($p -lt 2) { @(0, (-$jump)) } else { @($jump, 0) }) $part 1 1 $(if ($last -or $waveform) { 0 } else { 1 })
    }
    $y.Free(); if ($waveform -and -not $last) { Invoke-Gelu $z }
    return $z
}

function Invoke-Places([Grid]$x, $norm) {
    $y = New-Grid $x.Rows $x.Cols $x.Step
    Invoke-Loop Normalize-Places ($x.Rows * $x.Tiles) @($x.V, $x.At, $x.Row, $x.Step, $x.Cols, $x.Tiles, $norm[0], $norm[1], $y.V, $y.At, $y.Row); return $y
}
function Invoke-Linear([Grid]$x, [Mixer]$by) { $y = New-Grid $x.Rows $x.Cols $by.Step; Invoke-Mix $x $by @(0) $y; return $y }
# One transformer layer. With $other, it listens to the other side; without, to itself.
function Invoke-Transformer([Grid]$x, [Grid]$other, [string]$name) {
    $n = Invoke-Places $x $m["$name.norm1"]; $q = Invoke-Linear $n $m["$name.query"]
    if ($other) { $n.Free(); $n = Invoke-Places $other $m["$name.norm2"] }
    $kv = Invoke-Linear $n $m["$name.key_value"]; $n.Free()
    $places = $kv.Rows * $kv.Cols; $padded = [int]([Math]::Ceiling($places / (2 * $wide)) * 2 * $wide)
    $keys = New-Room ($padded * 384); $values = New-Room ($places * 384)
    Invoke-Loop Lay-Out 8 @($kv.V, $kv.At, $kv.Row, $kv.Cols, $places, $padded, $keys.V, $values.V); $kv.Free()
    $y = New-Grid $x.Rows $x.Cols 384; $tiles = [int]($x.Rows * [Math]::Ceiling($x.Cols / 24))
    Invoke-Loop Attend (8 * $tiles) @($q.V, $q.At, $q.Row, $keys.V, $values.V, $places, $padded, $y.V, $y.At, $y.Row, $x.Cols, $tiles); $q.Free(); $keys.Free(); $values.Free()
    $x2 = $x
    if ($other) { $x2 = New-Grid $x.Rows $x.Cols 384; [Array]::Copy($x.V, $x2.V, $x.V.Length) }      # the other side still needs x as it was
    $o = $m["$name.out_proj"]; $n = $m["$name.$(if ($other) { 'norm3' } else { 'norm2' })"]; $one = $m["$name.linear1"]; $two = $m["$name.linear2"]
    $tiles = $x.Rows * [int][Math]::Ceiling($x.Cols / 84); $sums = [double[]]::new(2 * $tiles)
    Invoke-Loop Feed-Forward $tiles @($x2.V, $x2.At, $x2.Row, $x2.Cols, $y.V, $y.At, $y.Row, $o.Weight, $o.Bias, $m["$name.gamma_1"], $n[0], $n[1], $one.Weight, $one.Bias, $m['gelu'], $two.Weight, $two.Bias, $m["$name.gamma_2"], $sums); $y.Free()
    $mean, $var = Join-Level $x2 384 1 $sums; $o = $m["$name.norm_out"]
    Invoke-Loop Normalize ($x2.Rows * $x2.Tiles) @($x2.V, $x2.At, $x2.Row, 384, $x2.Cols, $x2.Tiles, $mean, $var, $x2.Rows, $o[0], $o[1], 0, $m['gelu'], $m['ones'], $x2.V, $x2.At, $x2.Row)
    return $x2
}
function Add-Positions([Grid]$x, [float[]]$table) {
    Invoke-Loop Add-Scaled ($x.Rows * $x.Tiles) @($x.V, $x.At, $x.Row, $table, [long]0, ([long]$x.Cols * 384), 384, $x.Cols, $x.Tiles, $m['ones'])
}

# ==============================================================================================================================
# 4. The model: 7.8 seconds of stereo in, six stereo stems out
# ==============================================================================================================================
$size = 343980
# $mix is left, right, left, right. $watch, if given, is called with the name and grid of what each step leaves behind.
function Split-Piece([float[]]$mix, [float[]]$stems, [scriptblock]$watch) {
    # the spectrogram side and the waveform side, each brought to the same loudness
    $f = New-Grid 2048 336 4
    Invoke-Loop To-Spectrum ([int][Math]::Ceiling(336 / $wide)) @($mix, $size, $m['fourier.window'], $m['fourier.cos'], $m['fourier.sin'], $f.V, $f.At, $f.Row)
    if ($watch) { & $watch 'spectrum' $f 4 }
    $t = New-Grid 1 $size 2; [Array]::Copy($mix, 0, $t.V, $t.At, 2 * $size)
    $level = foreach ($g in $f, $t) {
        $mean, $var = Measure-Level $g $g.Step $false; $n = [double]$g.Rows * $g.Cols * $g.Step; $dev = [Math]::Sqrt([Math]::Max(0.0, $var[0]) * $n / ($n - 1))
        Invoke-Loop Shift-Level ($g.Rows * $g.Tiles) @($g.V, $g.At, $g.Row, $g.Step, $g.Cols, $g.Tiles, [float]$mean[0], [float](1 / (1e-5 + $dev))); , @([float]$mean[0], [float]$dev)
    }
    # down
    $skip = [Collections.Generic.Stack[Grid]]::new(); $skipT = [Collections.Generic.Stack[Grid]]::new(); $lengths = [Collections.Generic.Stack[int]]::new()
    foreach ($i in 0..3) {
        $channels = 48 -shl $i; $lengths.Push($t.Cols)
        $next = Invoke-Encoder $f "encoder.$i" $channels; if ($i -eq 0) { $f.Free(); Add-Grid $next $m['freq_emb'] $m['ones'] }; $f = $next; $skip.Push($f)
        $next = Invoke-Encoder $t "tencoder.$i" $channels; if ($i -eq 0) { $t.Free() }; $t = $next; $skipT.Push($t)
        if ($watch) { & $watch "f$($i + 1)" $f $channels; & $watch "t$($i + 1)" $t $channels }
    }
    # across: both sides listen to themselves and to each other
    $f = Invoke-Places $f $m['norm_in']; Add-Positions $f $m['positions']; $t = Invoke-Places $t $m['norm_in_t']; Add-Positions $t $m['positions_t']
    if ($watch) { & $watch 'a0' $f 384; & $watch 'b0' $t 384 }
    foreach ($i in 0..4) {
        if ($i % 2) { $f2 = Invoke-Transformer $f $t "layers.$i"; $t2 = Invoke-Transformer $t $f "layers_t.$i"; $f.Free(); $t.Free(); $f = $f2; $t = $t2 }
        else { $f = Invoke-Transformer $f $null "layers.$i"; $t = Invoke-Transformer $t $null "layers_t.$i" }
        if ($watch) { & $watch "a$($i + 1)" $f 384; & $watch "b$($i + 1)" $t 384 }
    }
    # up
    foreach ($i in 0..3) {
        $channels = 384 -shr $i
        $s = $skip.Pop(); $next = Invoke-Decoder $f $s "decoder.$i" $channels 336 ($i -eq 3); $f.Free(); $s.Free(); $f = $next
        $s = $skipT.Pop(); $next = Invoke-Decoder $t $s "tdecoder.$i" $channels $lengths.Pop() ($i -eq 3); $t.Free(); $s.Free(); $t = $next
        if ($watch) { & $watch "g$($i + 1)" $f $(if ($i -eq 3) { 24 } else { $channels / 2 }); & $watch "u$($i + 1)" $t $(if ($i -eq 3) { 12 } else { $channels / 2 }) }
    }
    # both sides back to sound, and together
    $frames = New-Room (6 * 336 * 8192)
    Invoke-Loop From-Spectrum ([int](2016 / $wide)) @($f.V, $f.At, $f.Row, $f.Step, $level[0][0], $level[0][1], $m['fourier.window_back'], $m['fourier.cos'], $m['fourier.sin'], $frames.V); $f.Free()
    Invoke-Loop Join-Sides 2016 @($frames.V, $t.V, $t.At, $t.Step, $level[1][0], $level[1][1], $size, $stems); $t.Free(); $frames.Free()
}

# ==============================================================================================================================
# 5. From the author's weights to the file this uses
# ==============================================================================================================================
# Sines and exponentials come from the operating system and can differ in their last digit from one to the next. These use only
# + - * and /, which are the same everywhere, so that the file comes out the same everywhere.
class Exact {
    static [double] Exp([double]$x) {
        $y = $x / 1024; $sum = 1.0; $term = 1.0
        for ($k = 1; $k -lt 12; $k++) { $term = $term * $y / $k; $sum += $term }
        for ($k = 0; $k -lt 10; $k++) { $sum *= $sum }
        return $sum
    }
    # cosine and sine
    static [double[]] Turn([double]$x) {
        $n = [Math]::Floor($x / 1.5707963267948966 + 0.5)
        $r = ($x - $n * 1.5707963267341256) - $n * 6.077100506506192e-11      # a quarter turn in two parts, so that little is lost
        $q = $r * $r; $c = 1.0; $s = $r; $a = 1.0; $b = $r
        for ($k = 1; $k -lt 10; $k++) { $a = -$a * $q / ((2 * $k - 1) * 2 * $k); $c += $a; $b = -$b * $q / (2 * $k * (2 * $k + 1)); $s += $b }
        switch ([int]($n % 4)) { 0 { return @($c, $s) } 1 { return @((-$s), $c) } 2 { return @((-$c), (-$s)) } }
        return @($s, (-$c))
    }
}

# A .safetensors file: eight bytes that say how long its header is, the header, and the numbers.
function Read-Safetensors([string]$path) {
    $raw = [IO.File]::ReadAllBytes($path); $size = [int][BitConverter]::ToUInt64($raw, 0); $index = [Text.Encoding]::UTF8.GetString($raw, 8, $size) | ConvertFrom-Json -AsHashtable
    $index.Remove('__metadata__'); return @{ Raw = $raw; Index = $index; Start = 8 + $size }
}

# Nothing is trained or changed. Every layer that mixes channels becomes one table, a row for each number that goes in and a column for each
# that comes out; that holds for the convolutions along frequency, time and both, the transposed ones, and attention. Whatever never changes
# is worked out once and stored: the Fourier window and its angles, the position tables, the frequency table, and a polynomial for GELU.
# $from is the author's file, as Read-Safetensors gives it.
function ConvertTo-DemucsModel([hashtable]$from, [string]$out) {
    $file = $from.Raw; $header = $from.Index; $numbers = $from.Start

    # The weights are 16-bit numbers. There are only 65,536 of those, so look their values up.
    $valueOf = [float[]]::new(65536)
    for ($i = 0; $i -lt 65536; $i++) { $valueOf[$i] = [float][BitConverter]::UInt16BitsToHalf([uint16]$i) }

    $unread = [Collections.Generic.HashSet[string]]::new([string[]]@($header.Keys))
    function Read-Weight([string]$name) {
        $entry = $header[$name]
        if (-not $entry -or $entry.dtype -ne 'F16') { throw "$name is missing or is not 16-bit" }
        $null = $unread.Remove($name)
        $from, $to = $entry.data_offsets
        $half = [uint16[]]::new(($to - $from) / 2)
        [Buffer]::BlockCopy($file, $numbers + $from, $half, 0, $to - $from)
        $value = [float[]]::new($half.Length)
        for ($i = 0; $i -lt $half.Length; $i++) { $value[$i] = $valueOf[$half[$i]] }
        return @{ Shape = [int[]]$entry.shape; Value = $value }
    }

    # ---- what goes into the new file ----
    $made = [ordered]@{}
    function Add-Table([string]$name, [int[]]$shape, [float[]]$value) {
        $size = 1; foreach ($n in $shape) { $size *= $n }
        if ($size -ne $value.Length) { throw "$name has $($value.Length) numbers, not $size" }
        $made[$name] = @{ Shape = $shape; Value = $value }
    }

    # Convolution or linear layer: [out, in, places] becomes [places x in, out].
    function Add-Mix([string]$name, [string]$as = $name) {
        $w = Read-Weight "$name.weight"
        $outs = $w.Shape[0]; $ins = $w.Shape[1]; $places = [int]($w.Value.Length / $outs / $ins)
        [float[]]$from = $w.Value; $to = [float[]]::new($from.Length); $i = 0
        for ($o = 0; $o -lt $outs; $o++) {
            for ($n = 0; $n -lt $ins; $n++) {
                for ($p = 0; $p -lt $places; $p++) { $to[($p * $ins + $n) * $outs + $o] = $from[$i]; $i++ }
            }
        }
        Add-Table "$as.weight" @(($places * $ins), $outs) $to
        Add-Table "$as.bias" @($outs) (Read-Weight "$name.bias").Value
    }

    # Transposed convolution of length 8 and step 4, with 2 cut off each end. Each place in the result hears two places of the input,
    # and which eighths of the kernel it uses repeats every 4 places. So it is four ordinary tables with two input places each:
    #   phase 0: this 2, previous 6    phase 1: this 3, previous 7    phase 2: next 0, this 4    phase 3: next 1, this 5
    function Add-Spread([string]$name) {
        $w = Read-Weight "$name.weight"
        $ins = $w.Shape[0]; $outs = $w.Shape[1]
        [float[]]$from = $w.Value; $to = [float[]]::new($from.Length); $at = 0
        foreach ($k in 2, 6, 3, 7, 0, 4, 1, 5) {
            for ($n = 0; $n -lt $ins; $n++) {
                for ($o = 0; $o -lt $outs; $o++) { $to[$at] = $from[($n * $outs + $o) * 8 + $k]; $at++ }
            }
        }
        Add-Table "$name.weight" @(4, (2 * $ins), $outs) $to
        Add-Table "$name.bias" @($outs) (Read-Weight "$name.bias").Value
    }

    function Add-Same([string]$name) { $w = Read-Weight $name; Add-Table $name $w.Shape $w.Value }

    # The first column is the query, the other two are key and value. Those two are always read from the same place, so they stay together.
    function Add-Attention([string]$name) {
        $w = (Read-Weight "$name.in_proj_weight").Value; $b = (Read-Weight "$name.in_proj_bias").Value; $c = 384
        foreach ($part in @('query', 0, 1), @('key_value', 1, 2)) {
            $outs = $part[2] * $c; $skip = $part[1] * $c; $to = [float[]]::new($outs * $c)
            for ($o = 0; $o -lt $outs; $o++) { $row = ($skip + $o) * $c; for ($n = 0; $n -lt $c; $n++) { $to[$n * $outs + $o] = $w[$row + $n] } }
            Add-Table "$name.$($part[0]).weight" @($c, $outs) $to
            Add-Table "$name.$($part[0]).bias" @($outs) $b[$skip..($skip + $outs - 1)]
        }
        Add-Mix "$name.out_proj"
    }

    # ---- the layers, in the order they run ----
    function Add-Residual([string]$name) {
        foreach ($i in 0, 1) {
            Add-Mix "$name.dconv.layers.$i.0"; Add-Same "$name.dconv.layers.$i.1.weight"; Add-Same "$name.dconv.layers.$i.1.bias"
            Add-Mix "$name.dconv.layers.$i.3"; Add-Same "$name.dconv.layers.$i.4.weight"; Add-Same "$name.dconv.layers.$i.4.bias"
            Add-Same "$name.dconv.layers.$i.6.scale"
        }
    }
    foreach ($i in 0..3) { foreach ($side in 'encoder', 'tencoder') { Add-Mix "$side.$i.conv"; Add-Residual "$side.$i"; Add-Mix "$side.$i.rewrite" } }
    foreach ($side in 'norm_in', 'norm_in_t') { Add-Same "crosstransformer.$side.weight"; Add-Same "crosstransformer.$side.bias" }
    foreach ($i in 0..4) {
        foreach ($side in 'layers', 'layers_t') {
            $name = "crosstransformer.$side.$i"
            Add-Attention "$name.$(if ($i % 2) { 'cross_attn' } else { 'self_attn' })"
            Add-Mix "$name.linear1"; Add-Mix "$name.linear2"
            foreach ($norm in @('norm1', 'norm2', 'norm_out') + @(if ($i % 2) { 'norm3' })) { Add-Same "$name.$norm.weight"; Add-Same "$name.$norm.bias" }
            Add-Same "$name.gamma_1.scale"; Add-Same "$name.gamma_2.scale"
        }
    }
    foreach ($i in 0..3) { foreach ($side in 'decoder', 'tdecoder') { Add-Mix "$side.$i.rewrite"; Add-Residual "$side.$i"; Add-Spread "$side.$i.conv_tr" } }

    # ---- what can be worked out ahead ----

    $tau = 6.283185307179586; $ln10000 = 9.210340371976184; $rootTau = [Math]::Sqrt($tau)


    # The frequency table is stored at a tenth of its size and added at a fifth of its strength.
    $emb = (Read-Weight 'freq_emb.embedding.weight').Value
    for ($i = 0; $i -lt $emb.Length; $i++) { $emb[$i] = $emb[$i] * 10 * 0.2 }
    Add-Table 'freq_emb' @(512, 48) $emb

    # Hann window. Going in, it carries the 1/64 that keeps energy the same (64 is the root of 4096). Coming back, it carries 64/4096 and
    # a division by 1.5, because four overlapping squared windows add up to 1.5 everywhere.
    $in = [float[]]::new(4096); $back = [float[]]::new(4096); $cos = [float[]]::new(4096); $sin = [float[]]::new(4096)
    for ($i = 0; $i -lt 4096; $i++) {
        $c, $s = [Exact]::Turn($tau * $i / 4096); $hann = 0.5 - 0.5 * $c
        $in[$i] = $hann / 64; $back[$i] = $hann / 64 / 1.5
        $cos[$i] = $c; $sin[$i] = $s
    }
    Add-Table 'fourier.window' @(4096) $in; Add-Table 'fourier.window_back' @(4096) $back
    Add-Table 'fourier.cos' @(4096) $cos; Add-Table 'fourier.sin' @(4096) $sin

    # Positions for the spectrogram, [8 bands, 336 frames, 384]: the first half tells the frame, the second half the band.
    $pos = [float[]]::new(8 * 336 * 384); $angle = [double[][]]::new(336 * 96)
    for ($k = 0; $k -lt 96; $k++) { $rate = [Exact]::Exp(-$ln10000 * $k / 96); for ($t = 0; $t -lt 336; $t++) { $angle[$t * 96 + $k] = [Exact]::Turn($t * $rate) } }
    for ($f = 0; $f -lt 8; $f++) {
        for ($t = 0; $t -lt 336; $t++) {
            $at = ($f * 336 + $t) * 384
            for ($k = 0; $k -lt 96; $k++) {
                $a = $angle[$t * 96 + $k]; $b = $angle[$f * 96 + $k]
                $pos[$at + 2 * $k] = $a[1]; $pos[$at + 2 * $k + 1] = $a[0]; $pos[$at + 192 + 2 * $k] = $b[1]; $pos[$at + 193 + 2 * $k] = $b[0]
            }
        }
    }
    Add-Table 'positions' @(8, 336, 384) $pos

    # Positions for the waveform, [1344 steps, 384]: cosines, then sines.
    $pos = [float[]]::new(1344 * 384)
    for ($k = 0; $k -lt 192; $k++) {
        $rate = [Exact]::Exp(-$ln10000 * $k / 191)
        for ($t = 0; $t -lt 1344; $t++) { $c, $s = [Exact]::Turn($t * $rate); $pos[$t * 384 + $k] = $c; $pos[$t * 384 + 192 + $k] = $s }
    }
    Add-Table 'positions_t' @(1344, 384) $pos

    # GELU is x times the share of a bell curve that lies below x. With a = |x|, that is
    #   gelu(x) = max(x, 0) - a * tail(a),   tail(a) = exp(-a*a/2) * smooth(a)
    # and smooth is a gentle curve. It is fitted here in u = 1/(1 + a/3), which runs from 1 down to 0, with Chebyshev points, so that no
    # table of someone else's constants is needed.
    function Get-Smooth([double]$a) {
        if ($a -gt 3) {      # continued fraction for the far tail
            $c = $a; for ($k = 200; $k -ge 1; $k--) { $c = $a + $k / $c }
            return 1 / $c / $rootTau
        }
        $sum = $a; $term = $a     # below 3, one half minus the area from 0 to a, as a series
        for ($k = 1; $k -lt 80; $k++) { $term *= $a * $a / (2 * $k + 1); $sum += $term }
        return 0.5 * [Exact]::Exp($a * $a / 2) - $sum / $rootTau
    }
    $order = 13; $c = [double[]]::new($order); $sample = [double[]]::new(64)
    for ($j = 0; $j -lt 64; $j++) { $u = 0.5 + 0.5 * [Exact]::Turn($tau * ($j + 0.5) / 128)[0]; $sample[$j] = Get-Smooth (3 / $u - 3) }
    for ($k = 0; $k -lt $order; $k++) {
        $sum = 0.0; for ($j = 0; $j -lt 64; $j++) { $sum += $sample[$j] * [Exact]::Turn($tau * $k * ($j + 0.5) / 128)[0] }
        $c[$k] = $sum * $(if ($k) { 2 } else { 1 }) / 64
    }
    # from Chebyshev polynomials in v = 2u - 1 to plain powers of v
    $power = [double[]]::new($order); $older = [double[]]::new($order); $old = [double[]]::new($order); $older[0] = 1; $old[1] = 1
    for ($k = 0; $k -lt $order; $k++) {
        $now = if ($k -eq 0) { $older } elseif ($k -eq 1) { $old } else {
            $next = [double[]]::new($order)
            for ($i = 0; $i -lt $order; $i++) { $next[$i] = $(if ($i) { 2 * $old[$i - 1] } else { 0 }) - $older[$i] }
            $older = $old; $old = $next; $next
        }
        for ($i = 0; $i -lt $order; $i++) { $power[$i] += $c[$k] * $now[$i] }
    }
    Add-Table 'gelu' @($order) ([float[]]$power)

    if ($unread.Count) { throw "These weights were not used: $($unread -join ', ')" }

    # ---- writing ----
    $at = 0L; $lines = foreach ($name in $made.Keys) { $size = 4L * $made[$name].Value.Length; "$name`t$($made[$name].Shape -join ',')`t$at`t$($at + $size)"; $at += $size }
    $text = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n") + "`n"); $space = (8 - $text.Length % 8) % 8
    $stream = [IO.File]::Create($out)
    try {
        $stream.Write([BitConverter]::GetBytes([ulong]($text.Length + $space)), 0, 8)
        $stream.Write($text, 0, $text.Length)
        for ($i = 0; $i -lt $space; $i++) { $stream.WriteByte(10) }
        foreach ($entry in $made.Values) {
            $raw = [byte[]]::new(4 * $entry.Value.Length); [Buffer]::BlockCopy($entry.Value, 0, $raw, 0, $raw.Length)
            $stream.Write($raw, 0, $raw.Length)
        }
    } finally { $stream.Dispose() }
}

# ==============================================================================================================================
# 6. What Split-Song.ps1 calls
# ==============================================================================================================================
$ModelHash = '5C4CE53D9B5650DBB1FCDEC6FE9C57948684C15AB62FFFCB7EF8D63DC6C1CC3B'      # the file made from the author's weights, on any machine
function Open-DemucsProcessor([string]$weights, [string]$folder) {
    $path = Join-Path $folder 'demucs-6s.tables'
    if (-not (Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $ModelHash) {
        Write-Host 'Arranging the weights for the processor, once'
        $null = [IO.Directory]::CreateDirectory($folder); $part = "$path.$PID.part"
        try {
            ConvertTo-DemucsModel (Read-Safetensors $weights) $part; $got = (Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash
            if ($got -ne $ModelHash) { throw "demucs-6s.tables came out different from what it should be (SHA-256 $got)." }
            [IO.File]::Move($part, $path, $true)
        } finally { if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part } }
    }
    return Import-Model $path
}
# Between left, right, left, right (how the loops want sound) and all of the left, then all of the right (how it comes in and goes out).
[LoopCompiler]::Add('Weave', { param([float[]]$x, [float[]]$y, [int]$n, [int]$from, [int]$to) for ([int]$i = $from; $i -lt $to; $i++) { $y[2 * $i] = $x[$i]; $y[2 * $i + 1] = $x[$n + $i] } })
[LoopCompiler]::Add('Unweave', { param([float[]]$x, [float[]]$y, [int]$n, [int]$from, [int]$to)
    for ([int]$s = $from; $s -lt $to; $s++) { [int]$o = 2 * $s * $n; for ([int]$i = 0; $i -lt $n; $i++) { $y[$o + $i] = $x[$o + 2 * $i]; $y[$o + $n + $i] = $x[$o + 2 * $i + 1] } }
})
# $mix is 343,980 samples of the left side, then as many of the right. Back come drums, bass, other, vocals, guitar and piano, each like that.
# It reads $m, the model that Open-DemucsProcessor gave.
function Invoke-DemucsProcessor([float[]]$mix) {
    $in = New-Room (2 * $size); Invoke-Loop Weave $size @($mix, $in.V, $size)
    $out = New-Room (12 * $size); Split-Piece $in.V $out.V; $in.Free()
    $stems = [float[]]::new(12 * $size); Invoke-Loop Unweave 6 @($out.V, $stems, $size); $out.Free(); return , $stems
}
