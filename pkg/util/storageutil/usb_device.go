package storageutil

import "errors"

type UsbDevice interface {
	// Member variable access
	GetPath() string
	GetVendorID() string
	GetProductID() string
	GetManufacturer() string
	GetProduct() string
	GetSerial() string
	GetMountPath() string
	// Functions
	BlockDevicePath() (string, bool)
	IsStorageDevice() bool
	Partitions() ([]Partition, error)
}

type usbDevice struct {
	Path         string `json:"path"`
	VendorID     string `json:"vendorID"`
	ProductID    string `json:"productID"`
	Manufacturer string `json:"manufacturer"`
	Product      string `json:"product"`
	Serial       string `json:"serial"`
	MountPath    string `json:"mountPath"`

	blockDevicePath string
	partitions      []Partition
}

func (u *usbDevice) GetPath() string {
	return u.Path
}

func (u *usbDevice) GetVendorID() string {
	return u.VendorID
}

func (u *usbDevice) GetProductID() string {
	return u.ProductID
}

func (u *usbDevice) GetManufacturer() string {
	return u.Manufacturer
}

func (u *usbDevice) GetProduct() string {
	return u.Product
}

func (u *usbDevice) GetSerial() string {
	return u.Serial
}

func (u *usbDevice) GetMountPath() string {
	return u.MountPath
}

func (u *usbDevice) BlockDevicePath() (string, bool) {
	if u.blockDevicePath == "" {
		return "", false
	}
	return u.blockDevicePath, true
}

func (u *usbDevice) IsStorageDevice() bool {
	return u.blockDevicePath != ""
}

func (u *usbDevice) Partitions() ([]Partition, error) {
	if u.blockDevicePath == "" {
		return nil, errors.New("block device not found")
	}
	return u.partitions, nil
}
