@minLength(12)
@maxLength(12)
param labId string
param adminName string
@secure()
param adminPasswords object

@description('Daily VM shutdown in UTC, HHmm. The runner separately removes the lab stack.')
@minLength(4)
@maxLength(4)
param shutdownUtc string

var location = 'germanywestcentral'
var prefix = 'tbx-${labId}'
var tags = {
  toolboxLabId: labId
}
var machines = [
  { name: 'DC01', ip: '10.77.0.4' }
  { name: 'DC02', ip: '10.77.0.5' }
  { name: 'SRV01', ip: '10.77.0.6' }
]

resource outbound 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: '${prefix}-egress'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource nat 'Microsoft.Network/natGateways@2024-05-01' = {
  name: '${prefix}-nat'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: {
    publicIpAddresses: [
      { id: outbound.id }
    ]
  }
}

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: '${prefix}-private'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'DenyInternetInbound'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourceAddressPrefix: 'Internet'
          destinationAddressPrefix: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource network 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: prefix
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: [ '10.77.0.0/24' ] }
    subnets: [
      {
        name: 'servers'
        properties: {
          addressPrefix: '10.77.0.0/24'
          defaultOutboundAccess: false
          natGateway: { id: nat.id }
          networkSecurityGroup: { id: nsg.id }
        }
      }
    ]
  }
}

resource interfaces 'Microsoft.Network/networkInterfaces@2024-05-01' = [for machine in machines: {
  name: '${prefix}-${machine.name}-nic'
  location: location
  tags: tags
  properties: {
    enableAcceleratedNetworking: true
    ipConfigurations: [
      {
        name: 'private'
        properties: {
          subnet: { id: network.properties.subnets[0].id }
          privateIPAllocationMethod: 'Static'
          privateIPAddress: machine.ip
        }
      }
    ]
  }
}]

resource servers 'Microsoft.Compute/virtualMachines@2025-11-01' = [for (machine, i) in machines: {
  name: '${prefix}-${machine.name}'
  location: location
  tags: tags
  properties: {
    hardwareProfile: { vmSize: 'Standard_D2as_v6' }
    osProfile: {
      computerName: machine.name
      adminUsername: adminName
      // Each machine gets a separate entry from the secure object parameter.
      #disable-next-line use-secure-value-for-secure-inputs
      adminPassword: adminPasswords[machine.name]
      windowsConfiguration: { provisionVMAgent: true }
    }
    // Only the member runs nested Hyper-V. Keep Secure Boot and vTPM on both controllers.
    securityProfile: machine.name == 'SRV01' ? {
      securityType: 'Standard'
    } : {
      securityType: 'TrustedLaunch'
      uefiSettings: { secureBootEnabled: true, vTpmEnabled: true }
    }
    storageProfile: {
      diskControllerType: 'NVMe'
      imageReference: {
        publisher: 'MicrosoftWindowsServer'
        offer: 'WindowsServer'
        sku: '2025-datacenter-g2'
        version: 'latest'
      }
      osDisk: {
        name: '${prefix}-${machine.name}-os'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: { storageAccountType: 'StandardSSD_LRS' }
      }
    }
    networkProfile: {
      networkInterfaces: [
        { id: interfaces[i].id }
      ]
    }
  }
}]

resource shutdown 'Microsoft.DevTestLab/schedules@2018-09-15' = [for (machine, i) in machines: {
  name: 'shutdown-computevm-${prefix}-${machine.name}'
  location: location
  tags: tags
  properties: {
    status: 'Enabled'
    taskType: 'ComputeVmShutdownTask'
    dailyRecurrence: { time: shutdownUtc }
    timeZoneId: 'UTC'
    notificationSettings: { status: 'Disabled' }
    targetResourceId: servers[i].id
  }
}]
