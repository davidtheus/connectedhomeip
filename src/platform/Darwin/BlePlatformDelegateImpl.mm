/*
 *
 *    Copyright (c) 2020 Project CHIP Authors
 *    Copyright (c) 2015-2017 Nest Labs, Inc.
 *
 *    Licensed under the Apache License, Version 2.0 (the "License");
 *    you may not use this file except in compliance with the License.
 *    You may obtain a copy of the License at
 *
 *        http://www.apache.org/licenses/LICENSE-2.0
 *
 *    Unless required by applicable law or agreed to in writing, software
 *    distributed under the License is distributed on an "AS IS" BASIS,
 *    WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 *    See the License for the specific language governing permissions and
 *    limitations under the License.
 */

/**
 *    @file
 *          Provides an implementation of BlePlatformDelegate for Darwin platforms.
 */

#if !__has_feature(objc_arc)
#error This file must be compiled with ARC. Use -fobjc-arc flag (or convert project to ARC).
#endif

#include <ble/Ble.h>
#include <lib/support/logging/CHIPLogging.h>
#include <platform/CHIPDeviceLayer.h>
#include <platform/Darwin/BlePlatformDelegateImpl.h>
#include <platform/Darwin/BleUtils.h>

#import <CoreBluetooth/CoreBluetooth.h>

using namespace chip::Ble;
using chip::System::PacketBufferHandle;

// Forward declaration of the synthetic write-confirmation helper added to MTRBleConnection
// in BleConnectionDelegateImpl.mm. Declared here as an informal NSObject category so ARC
// can correctly type-check the call in SendWriteRequest without pulling in the full
// BleConnectionDelegateImpl header. Calling -notifyWriteConfirmationForCharacteristic:
// on any object that does not implement it is guarded by -respondsToSelector:.
@interface NSObject (BleWriteConfirmationSupport)
- (void)notifyWriteConfirmationForCharacteristic:(CBCharacteristic *)characteristic
                                      peripheral:(CBPeripheral *)peripheral;
@end

namespace chip {
namespace DeviceLayer {
    namespace Internal {

        namespace {
            CBCharacteristic * FindCharacteristic(CBPeripheral * peripheral, const ChipBleUUID * svcId, const ChipBleUUID * charId)
            {
                VerifyOrReturnValue(svcId != nullptr && charId != nullptr, nil);
                CBUUID * cbSvcId = CBUUIDFromBleUUID(*svcId);
                for (CBService * service in peripheral.services) {
                    if ([service.UUID isEqual:cbSvcId]) {
                        CBUUID * cbCharId = CBUUIDFromBleUUID(*charId);
                        for (CBCharacteristic * characteristic in service.characteristics) {
                            if ([characteristic.UUID isEqual:cbCharId]) {
                                return characteristic;
                            }
                        }
                        break;
                    }
                }
                return nil;
            }
        }

        CHIP_ERROR BlePlatformDelegateImpl::SubscribeCharacteristic(
            BLE_CONNECTION_OBJECT connObj, const ChipBleUUID * svcId, const ChipBleUUID * charId)
        {
            CBPeripheral * peripheral = CBPeripheralFromBleConnObject(connObj);
            CBCharacteristic * characteristic = FindCharacteristic(peripheral, svcId, charId);
            VerifyOrReturnError(characteristic != nil, BLE_ERROR_GATT_SUBSCRIBE_FAILED);
            [peripheral setNotifyValue:YES forCharacteristic:characteristic];
            return CHIP_NO_ERROR;
        }

        CHIP_ERROR BlePlatformDelegateImpl::UnsubscribeCharacteristic(
            BLE_CONNECTION_OBJECT connObj, const ChipBleUUID * svcId, const ChipBleUUID * charId)
        {
            CBPeripheral * peripheral = CBPeripheralFromBleConnObject(connObj);
            CBCharacteristic * characteristic = FindCharacteristic(peripheral, svcId, charId);
            VerifyOrReturnError(characteristic != nil, BLE_ERROR_GATT_UNSUBSCRIBE_FAILED);
            [peripheral setNotifyValue:NO forCharacteristic:characteristic];
            return CHIP_NO_ERROR;
        }

        CHIP_ERROR BlePlatformDelegateImpl::CloseConnection(BLE_CONNECTION_OBJECT connObj)
        {
            CBPeripheral * peripheral = CBPeripheralFromBleConnObject(connObj);

            // CoreBluetooth API requires a CBCentralManager to close a connection which is a property of the peripheral.
            CBCentralManager * manager = (CBCentralManager *) [peripheral valueForKey:@"manager"];
            if (manager != nil)
                [manager cancelPeripheralConnection:peripheral];

            // TODO: This does not cause our BleConnectionDelegateImpl to let go of the CBPeripheral
            // since MTRBleConnection does not implement centralManager:didDisconnectPeripheral:error:

            return CHIP_NO_ERROR;
        }

        uint16_t BlePlatformDelegateImpl::GetMTU(BLE_CONNECTION_OBJECT connObj) const
        {
            CBPeripheral * peripheral = CBPeripheralFromBleConnObject(connObj);

            // The negotiated mtu length is a property of the peripheral.
            uint16_t mtuLength = [[peripheral valueForKey:@"mtuLength"] unsignedShortValue];
            ChipLogProgress(Ble, "ATT MTU = %u", mtuLength);

            return mtuLength;
        }

        CHIP_ERROR BlePlatformDelegateImpl::SendIndication(
            BLE_CONNECTION_OBJECT connObj, const ChipBleUUID * svcId, const ChipBleUUID * charId, PacketBufferHandle pBuf)
        {
            return CHIP_ERROR_NOT_IMPLEMENTED;
        }

        CHIP_ERROR BlePlatformDelegateImpl::SendWriteRequest(
            BLE_CONNECTION_OBJECT connObj, const ChipBleUUID * svcId, const ChipBleUUID * charId, PacketBufferHandle pBuf)
        {
            CBPeripheral * peripheral = CBPeripheralFromBleConnObject(connObj);
            CBCharacteristic * characteristic = FindCharacteristic(peripheral, svcId, charId);
            VerifyOrReturnError(characteristic != nil && !pBuf.IsNull(), BLE_ERROR_GATT_WRITE_FAILED);
            NSData * data = [NSData dataWithBytes:pBuf->Start() length:pBuf->DataLength()]; // copies data, pBuf can be freed

            // Determine write type based on what the device's C1 characteristic actually supports.
            // IMPORTANT: Prefer WriteWithoutResponse over WriteWithResponse when both are available.
            //
            // With kCBOptionUsecase=271 (required on iOS 17+ for Matter BLE commissioning), iOS
            // intercepts GATT operations and BLOCKS WriteWithResponse writes to C1, firing
            // peripheral:didWriteValueForCharacteristic:error: with a non-nil ATT error which
            // terminates the PASE session. WriteWithoutResponse is the correct path — iOS allows
            // it through, and the CHIP PASE state machine gets its HandleWriteConfirmation via
            // the synthetic notifyWriteConfirmationForCharacteristic: callback below.
            //
            // Additionally, some devices (e.g. Sunricher) only advertise WriteWithoutResponse
            // and NOT WriteWithResponse. Forcing WriteWithResponse caused CBErrorDomain Code=8
            // ("The specified UUID is not allowed for this operation") before kCBOptionUsecase=271.
            BOOL supportsWriteWithResponse = (characteristic.properties & CBCharacteristicPropertyWrite) != 0;
            BOOL supportsWriteWithoutResponse = (characteristic.properties & CBCharacteristicPropertyWriteWithoutResponse) != 0;

            CBCharacteristicWriteType writeType;
            if (supportsWriteWithoutResponse) {
                writeType = CBCharacteristicWriteWithoutResponse;
                ChipLogProgress(Ble, "C1 characteristic using WriteWithoutResponse (properties=0x%02X)",
                    (unsigned int) characteristic.properties);
            } else if (supportsWriteWithResponse) {
                writeType = CBCharacteristicWriteWithResponse;
                ChipLogProgress(Ble, "C1 characteristic using WriteWithResponse only (properties=0x%02X) — WriteWithoutResponse not available",
                    (unsigned int) characteristic.properties);
            } else {
                ChipLogError(Ble, "C1 characteristic supports neither Write nor WriteWithoutResponse (properties=0x%02X)",
                    (unsigned int) characteristic.properties);
                return BLE_ERROR_GATT_WRITE_FAILED;
            }

            [peripheral writeValue:data forCharacteristic:characteristic type:writeType];

            // For WriteWithoutResponse, iOS does NOT call peripheral:didWriteValueForCharacteristic:error:.
            // The CHIP PASE state machine requires HandleWriteConfirmation before it processes the
            // response arriving on C2 (notify). Synthesize the confirmation asynchronously — after
            // SendWriteRequest returns — so the CHIP state machine can advance to "awaiting response"
            // by the time the callback fires.
            if (writeType == CBCharacteristicWriteWithoutResponse) {
                id delegate = peripheral.delegate;
                CBCharacteristic * capturedChar = characteristic;
                CBPeripheral * capturedPeripheral = peripheral;
                dispatch_async(chip::DeviceLayer::PlatformMgrImpl().GetWorkQueue(), ^{
                    if ([delegate respondsToSelector:@selector(notifyWriteConfirmationForCharacteristic:peripheral:)]) {
                        [delegate notifyWriteConfirmationForCharacteristic:capturedChar peripheral:capturedPeripheral];
                    }
                });
            }

            return CHIP_NO_ERROR;
        }

    } // namespace Internal
} // namespace DeviceLayer
} // namespace chip
