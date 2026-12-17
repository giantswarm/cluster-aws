{{- define "karpenter-machine-pools" }}
{{- range $name, $value := .Values.global.nodePools | default .Values.cluster.providerIntegration.workers.defaultNodePools }}
{{- if eq $value.type "karpenter" }}
apiVersion: infrastructure.cluster.x-k8s.io/v1alpha1
kind: KarpenterMachinePool
metadata:
  labels:
    giantswarm.io/machine-pool: {{ include "resource.default.name" $ }}-{{ $name }}
    {{- include "labels.common" $ | nindent 4 }}
    app.kubernetes.io/version: {{ $.Chart.AppVersion | quote }}
  name: {{ include "resource.default.name" $ }}-{{ $name }}
  namespace: {{ $.Release.Namespace }}
spec:
  ec2NodeClass:
    amiSelectorTerms:
      - name: {{ include "karpenterImageName" (merge (dict "architecture" ($value.architecture | default "x86_64")) $) | trim }}
        owner: {{ if hasPrefix "cn-" (include "aws-region" $) }}"306934455918"{{else}}"706635527432"{{end}}
    blockDeviceMappings:
    - deviceName: /dev/xvda
      ebs:
        volumeSize: {{ $value.rootVolumeSizeGB | default 15 | max 15 }}Gi
        volumeType: gp3
        deleteOnTermination: true
    - deviceName: /dev/xvdd
      {{- /*
          Karpenter sizes a node's ephemeral-storage from the volume that holds the kubelet root dir. By default that is
          /var/lib on /dev/xvdd. With `kubeletVolume: instanceStore`, /var/lib/kubelet is a RAID0 over the NVMe instance
          store (see setup-instance-store.sh), so `instanceStorePolicy: RAID0` below makes Karpenter use its total size.
      */}}
      {{- if include "usesInstanceStoreForKubelet" $value | ne "true" }}
      rootVolume: true
      {{- end }}
      ebs:
        encrypted: true
        volumeSize: {{ $value.libVolumeSizeGB | default 120 }}Gi
        volumeType: gp3
        deleteOnTermination: true
    - deviceName: /dev/xvde
      ebs:
        encrypted: true
        volumeSize: {{ $value.logVolumeSizeGB | default 30}}Gi
        volumeType: gp3
        deleteOnTermination: true
    instanceProfile: {{ include "resource.default.name" $ }}-worker
    {{- if include "usesInstanceStoreForKubelet" $value | eq "true" }}
    instanceStorePolicy: RAID0
    {{- end }}
    kubelet:
      evictionHard:
        memory.available: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.evictionHard.memoryAvailable | quote }}
        imagefs.available: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.evictionHard.imagefsAvailable | quote }}
      systemReserved:
        cpu: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.systemReserved.cpu }}
        memory: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.systemReserved.memory }}
      kubeReserved:
        cpu: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.kubeReserved.cpu }}
        memory: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.kubeReserved.memory }}
        ephemeral-storage: {{ $.Values.cluster.internal.advancedConfiguration.kubelet.kubeReserved.ephemeralStorage }}
      maxPods: {{ include "maxPodsAbsolute" $ }}
    metadataOptions:
      {{- if eq $.Values.global.connectivity.cilium.ipamMode "eni" }}
      httpPutResponseHopLimit: 2
      {{- else }}
      httpPutResponseHopLimit: 3
      {{- end }}
      httpTokens: {{ $.Values.global.providerSpecific.instanceMetadataOptions.httpTokens | quote }}
    securityGroupSelectorTerms:
    - tags:
        sigs.k8s.io/cluster-api-provider-aws/cluster/{{ include "resource.default.name" $ }}: owned
        sigs.k8s.io/cluster-api-provider-aws/role: node
    - tags:
        sigs.k8s.io/cluster-api-provider-aws/cluster/{{ include "resource.default.name" $ }}: owned
        sigs.k8s.io/cluster-api-provider-aws/role: lb
    {{- if $value.additionalSecurityGroups }}
    {{- range $value.additionalSecurityGroups }}
    - id: {{ .id | quote }}
    {{- end }}
    {{- end }}
    tags:
      Name: {{ include "resource.default.name" $ }}-{{ $name }}
    subnetSelectorTerms:
    - tags:
        {{- /* Private clusters are still reconciled by aws-vpc-operator while CAPA has no support for fully private clusers, and the operator's tag differs */}}
        {{- if eq $.Values.global.connectivity.vpcMode "private" }}
        github.com/giantswarm/aws-vpc-operator/{{ include "resource.default.name" $ }}: owned
        {{- else }}
        sigs.k8s.io/cluster-api-provider-aws/cluster/{{ include "resource.default.name" $ }}: owned
        {{- end }}
        {{- if not $value.subnetTags }}
        giantswarm.io/role: "nodes"
        {{- else }}
        {{- range $value.subnetTags }}
        {{- range $key, $val := . }}
        {{ $key | quote }}: {{ $val | quote }}
        {{- end }}
        {{- end }}
        {{- end }}
  nodePool:
    {{- $isStatic := hasKey $value "replicas" }}
    {{- $limits := $value.limits | default dict }}
    disruption:
      {{- /* Required by the CRD, but Karpenter ignores consolidation for static node pools */}}
      consolidateAfter: {{ $isStatic | ternary "Never" ($value.consolidateAfter | default "1h") }}
      {{- with $value.consolidationPolicy }}
      consolidationPolicy: {{ . }}
      {{- end }}
      {{- with (coalesce $value.disruptionBudgets $value.consolidationBudgets) }}
      budgets:
      {{- toYaml . | nindent 8 }}
      {{- end }}
    {{- if $isStatic }}
    {{- if and (hasKey $limits "nodes") (le (float64 $limits.nodes) (float64 $value.replicas)) }}
    {{- fail (printf "node pool %q: `limits.nodes` must be greater than `replicas`, otherwise Karpenter cannot replace nodes" $name) }}
    {{- end }}
    replicas: {{ $value.replicas }}
    {{- if hasKey $limits "nodes" }}
    limits:
      nodes: {{ $limits.nodes }}
    {{- end }}
    {{- else }}
    limits:
      cpu: {{ $limits.cpu | default "1000" }}
      memory: {{ $limits.memory | default "1000Gi" }}
      {{- if hasKey $limits "nodes" }}
      nodes: {{ $limits.nodes }}
      {{- end }}
    {{- end }}
    template:
      metadata:
        labels:
          giantswarm.io/machine-pool: {{ include "resource.default.name" $ }}-{{ $name }}
          {{- with $value.customNodeLabels }}
          {{- range . }}
          {{- $parts := splitList "=" . }}
          {{- if eq (len $parts) 2 }}
          {{ index $parts 0 | quote }}: {{ index $parts 1 | quote }}
          {{- end }}
          {{- end }}
          {{- end }}
      spec:
        {{- with $value.expireAfter }}
        expireAfter: {{ . }}
        {{- end }}
        requirements:
        {{- range $value.requirements }}
        - key: {{ .key }}
          operator: {{ .operator }}
          values:
            {{- range .values }}
            - "{{ . }}"
            {{- end }}
        {{- else }}
        - key: karpenter.k8s.aws/instance-family
          operator: NotIn
          values:
          - t3
          - t3a
          - t2
        - key: karpenter.sh/capacity-type
          operator: In
          values:
          - spot
          - on-demand
        - key: karpenter.k8s.aws/instance-cpu
          operator: In
          values:
          - "4"
          - "8"
          - "16"
          - "32"
        - key: karpenter.k8s.aws/instance-hypervisor
          operator: In
          values:
          - nitro
        - key: kubernetes.io/arch
          operator: In
          values:
          - {{ include "getArchitecture" (merge (dict "architecture" ($value.architecture | default "x86_64")) $) }}
        - key: kubernetes.io/os
          operator: In
          values:
          - linux
        {{- end }}
        {{- /*
            Putting `/var/lib/kubelet` on the instance store needs an instance type that has one.
            Karpenter sets `instance-local-nvme` only for instance types whose instance store is
            NVMe-attached, which is the only kind `setup-instance-store.sh` finds. On top of that,
            the `d` families are the NVMe-attached ones built from HDDs rather than SSDs, which
            would defeat the point of moving the kubelet directory off the EBS volume.
        */}}
        {{- if include "usesInstanceStoreForKubelet" $value | eq "true" }}
        - key: karpenter.k8s.aws/instance-local-nvme
          operator: Exists
        - key: karpenter.k8s.aws/instance-category
          operator: NotIn
          values:
          - d
        {{- end }}
        {{- /*
            Karpenter nodes register with the `karpenter.sh/do-not-sync-taints=true` kubelet label (see
            `awsWorkersNodeLabels`), so Karpenter does not copy the `taints` and `startupTaints` below onto the Node.
            They only tell Karpenter which taints the nodes will have, for its scheduling simulation. The actual
            node taints come from kubelet (`KubeadmConfig` rendered by the `cluster` chart), so any taint added
            here must also be registered there, e.g. via `customNodeTaints` or `karpenterNodePoolTaints`.
            Labels are not affected: Karpenter still applies the `labels` below to the Node.
            See https://github.com/kubernetes-sigs/karpenter/issues/1772
        */}}
        startupTaints:
        - effect: NoSchedule
          key: node.cluster.x-k8s.io/uninitialized
          value: "true"
        - effect: NoSchedule
          key: node.cilium.io/agent-not-ready
          value: "true"
        - effect: NoExecute
          key: ebs.csi.aws.com/agent-not-ready
          value: "true"
        {{- $taints := concat ($value.customNodeTaints | default list) (include "karpenterNodePoolTaints" $value | fromYamlArray) }}
        {{- with $taints }}
        taints:
        {{- range . }}
        - key: {{ .key | quote }}
          effect: {{ .effect | quote }}
          {{- if .value }}
          value: {{ .value | quote }}
          {{- end }}
        {{- end }}
        {{- end }}
        terminationGracePeriod: {{ $value.terminationGracePeriod | default "30m" }}
---
{{ end }}
{{ end }}
{{- end -}}
